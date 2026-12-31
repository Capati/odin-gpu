package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import artifact "../../artifact"
import gpu "../../.."
import shader "../.."

@(private = "file")
Compare_Report :: struct {
    files:       int,
    packages_ok: int,
    failed:      [dynamic]string,
    diffs:       [dynamic]string,
}

@(private = "file")
record_diff :: proc(report: ^Compare_Report, format: string, args: ..any) {
    append(&report.diffs, fmt.aprintf(format, ..args, allocator = context.allocator))
}

@(private = "file")
check_equal_str :: proc(report: ^Compare_Report, path: string, what: string, got, want: string) -> bool {
    if got != want {
        record_diff(report, "%s: %s: got %q want %q", path, what, got, want)
        return false
    }
    return true
}

@(private = "file")
check_equal_int :: proc(report: ^Compare_Report, path: string, what: string, got, want: int) -> bool {
    if got != want {
        record_diff(report, "%s: %s: got %d want %d", path, what, got, want)
        return false
    }
    return true
}

@(private = "file")
check_equal_bool :: proc(
    report: ^Compare_Report,
    path: string,
    what: string,
    got, want: bool,
) -> bool {
    if got != want {
        record_diff(report, "%s: %s: got %v want %v", path, what, got, want)
        return false
    }
    return true
}

@(private = "file")
compare_d3d_config :: proc(
    report: ^Compare_Report,
    path, label: string,
    cfg: artifact.D3D_Compiler_Config,
    stage: shader.Ir_Shader_Stage,
) {
    profile := "cs_5_0"
    #partial switch stage {
    case .Vertex:
        profile = "vs_5_0"
    case .Fragment:
        profile = "ps_5_0"
    case .Compute:
        profile = "cs_5_0"
    }
    check_equal_int(
        report,
        path,
        fmt.tprintf("%s shader model", label),
        int(cfg.shader_model),
        int(artifact.Hlsl_Shader_Model.V5_0),
    )
    check_equal_int(
        report,
        path,
        fmt.tprintf("%s compiler", label),
        int(cfg.compiler),
        int(artifact.Hlsl_Compiler.Fxc),
    )
    check_equal_str(
        report,
        path,
        fmt.tprintf("%s hlsl entry", label),
        cfg.hlsl_entry,
        "oda_main",
    )
    check_equal_str(
        report,
        path,
        fmt.tprintf("%s profile", label),
        cfg.profile,
        profile,
    )
    expected_flags: [6]string
    expected_flags[0] = "/nologo"
    expected_flags[1] = "/Ges"
    expected_flags[2] = "/T"
    expected_flags[3] = profile
    expected_flags[4] = "/E"
    expected_flags[5] = "oda_main"
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s compiler flag count", label),
        len(cfg.compiler_flags),
        len(expected_flags),
    ) {
        for flag, i in expected_flags {
            check_equal_str(
                report,
                path,
                fmt.tprintf("%s compiler flag %d", label, i),
                cfg.compiler_flags[i],
                flag,
            )
        }
    }
}

@(private = "file")
compare_d3d11_metadata :: proc(
    report: ^Compare_Report,
    path, label: string,
    got, want: artifact.D3D11_Entry_Metadata,
) {
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s binding count", label),
        len(got.bindings),
        len(want.bindings),
    ) {
        for binding, i in got.bindings {
            expected := want.bindings[i]
            prefix := fmt.tprintf("%s binding %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s group", prefix), int(binding.group), int(expected.group))
            check_equal_int(report, path, fmt.tprintf("%s id", prefix), int(binding.binding), int(expected.binding))
            check_equal_int(report, path, fmt.tprintf("%s class", prefix), int(binding.class), int(expected.class))
            check_equal_int(report, path, fmt.tprintf("%s space", prefix), int(binding.space), int(expected.space))
            check_equal_int(report, path, fmt.tprintf("%s register", prefix), int(binding.register), int(expected.register))
            check_equal_int(report, path, fmt.tprintf("%s role", prefix), int(binding.role), int(expected.role))
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s resource count", label),
        len(got.resources),
        len(want.resources),
    ) {
        for resource, i in got.resources {
            expected := want.resources[i]
            prefix := fmt.tprintf("%s resource %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s class", prefix), int(resource.class), int(expected.class))
            check_equal_int(report, path, fmt.tprintf("%s space", prefix), int(resource.space), int(expected.space))
            check_equal_int(report, path, fmt.tprintf("%s register", prefix), int(resource.register), int(expected.register))
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s input count", label),
        len(got.inputs),
        len(want.inputs),
    ) {
        for input, i in got.inputs {
            expected := want.inputs[i]
            prefix := fmt.tprintf("%s input %d", label, i)
            check_equal_str(report, path, fmt.tprintf("%s semantic", prefix), input.semantic_name, expected.semantic_name)
            check_equal_int(report, path, fmt.tprintf("%s semantic index", prefix), int(input.semantic_index), int(expected.semantic_index))
            check_equal_int(report, path, fmt.tprintf("%s component type", prefix), int(input.component_type), int(expected.component_type))
            check_equal_int(report, path, fmt.tprintf("%s mask", prefix), int(input.mask), int(expected.mask))
            check_equal_int(report, path, fmt.tprintf("%s location", prefix), int(input.shader_location), int(expected.shader_location))
            check_equal_bool(report, path, fmt.tprintf("%s has location", prefix), input.has_shader_location, expected.has_shader_location)
        }
    }
    check_equal_bool(
        report,
        path,
        fmt.tprintf("%s uses vertex id", label),
        got.builtins.uses_vertex_id,
        want.builtins.uses_vertex_id,
    )
    check_equal_bool(
        report,
        path,
        fmt.tprintf("%s uses instance id", label),
        got.builtins.uses_instance_id,
        want.builtins.uses_instance_id,
    )
    check_equal_bool(
        report,
        path,
        fmt.tprintf("%s has offset contract", label),
        got.builtins.has_offset_contract,
        want.builtins.has_offset_contract,
    )
    check_equal_int(report, path, fmt.tprintf("%s internal space", label), int(got.internal_space), int(want.internal_space))
    check_equal_int(report, path, fmt.tprintf("%s internal register", label), int(got.internal_register), int(want.internal_register))
    check_equal_bool(report, path, fmt.tprintf("%s has immediate", label), got.has_immediate, want.has_immediate)
    check_equal_int(report, path, fmt.tprintf("%s immediate space", label), int(got.immediate_space), int(want.immediate_space))
    check_equal_int(report, path, fmt.tprintf("%s immediate register", label), int(got.immediate_register), int(want.immediate_register))
    check_equal_int(report, path, fmt.tprintf("%s immediate size", label), int(got.immediate_size), int(want.immediate_size))
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s external texture count", label),
        len(got.external_textures),
        len(want.external_textures),
    ) {
        for ext, i in got.external_textures {
            expected := want.external_textures[i]
            prefix := fmt.tprintf("%s external texture %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s group", prefix), int(ext.group), int(expected.group))
            check_equal_int(report, path, fmt.tprintf("%s binding", prefix), int(ext.binding), int(expected.binding))
            for plane in 0 ..< 3 {
                check_equal_int(
                    report,
                    path,
                    fmt.tprintf("%s plane %d space", prefix, plane),
                    int(ext.planes[plane].space),
                    int(expected.planes[plane].space),
                )
                check_equal_int(
                    report,
                    path,
                    fmt.tprintf("%s plane %d register", prefix, plane),
                    int(ext.planes[plane].register),
                    int(expected.planes[plane].register),
                )
            }
            check_equal_int(report, path, fmt.tprintf("%s params space", prefix), int(ext.params.space), int(expected.params.space))
            check_equal_int(report, path, fmt.tprintf("%s params register", prefix), int(ext.params.register), int(expected.params.register))
        }
    }
}

@(private = "file")
compare_gl_metadata :: proc(
    report: ^Compare_Report,
    path, label: string,
    got, want: artifact.GL_Entry_Metadata,
) {
    check_equal_int(report, path, fmt.tprintf("%s immediate size", label), int(got.immediate_size), int(want.immediate_size))
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s block count", label),
        len(got.blocks),
        len(want.blocks),
    ) {
        for block, i in got.blocks {
            expected := want.blocks[i]
            prefix := fmt.tprintf("%s block %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s group", prefix), int(block.group), int(expected.group))
            check_equal_int(report, path, fmt.tprintf("%s binding", prefix), int(block.binding), int(expected.binding))
            check_equal_str(report, path, fmt.tprintf("%s name", prefix), block.glsl_name, expected.glsl_name)
            check_equal_bool(report, path, fmt.tprintf("%s writable", prefix), block.storage_writable, expected.storage_writable)
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s storage block count", label),
        len(got.ssbos),
        len(want.ssbos),
    ) {
        for block, i in got.ssbos {
            expected := want.ssbos[i]
            prefix := fmt.tprintf("%s storage block %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s group", prefix), int(block.group), int(expected.group))
            check_equal_int(report, path, fmt.tprintf("%s binding", prefix), int(block.binding), int(expected.binding))
            check_equal_str(report, path, fmt.tprintf("%s name", prefix), block.glsl_name, expected.glsl_name)
            check_equal_bool(report, path, fmt.tprintf("%s writable", prefix), block.storage_writable, expected.storage_writable)
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s image count", label),
        len(got.images),
        len(want.images),
    ) {
        for image, i in got.images {
            expected := want.images[i]
            prefix := fmt.tprintf("%s image %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s group", prefix), int(image.group), int(expected.group))
            check_equal_int(report, path, fmt.tprintf("%s binding", prefix), int(image.binding), int(expected.binding))
            check_equal_str(report, path, fmt.tprintf("%s name", prefix), image.glsl_name, expected.glsl_name)
            check_equal_int(report, path, fmt.tprintf("%s dimension", prefix), int(image.dimension), int(expected.dimension))
            check_equal_int(report, path, fmt.tprintf("%s format", prefix), int(image.format), int(expected.format))
            check_equal_int(report, path, fmt.tprintf("%s access", prefix), int(image.access), int(expected.access))
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s sampler count", label),
        len(got.samplers),
        len(want.samplers),
    ) {
        for sampler, i in got.samplers {
            expected := want.samplers[i]
            prefix := fmt.tprintf("%s sampler %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s texture group", prefix), int(sampler.texture_group), int(expected.texture_group))
            check_equal_int(report, path, fmt.tprintf("%s texture binding", prefix), int(sampler.texture_binding), int(expected.texture_binding))
            check_equal_bool(report, path, fmt.tprintf("%s has sampler", prefix), sampler.has_sampler, expected.has_sampler)
            check_equal_int(report, path, fmt.tprintf("%s sampler group", prefix), int(sampler.sampler_group), int(expected.sampler_group))
            check_equal_int(report, path, fmt.tprintf("%s sampler binding", prefix), int(sampler.sampler_binding), int(expected.sampler_binding))
            check_equal_str(report, path, fmt.tprintf("%s name", prefix), sampler.glsl_name, expected.glsl_name)
            check_equal_int(report, path, fmt.tprintf("%s dimension", prefix), int(sampler.dimension), int(expected.dimension))
            check_equal_int(report, path, fmt.tprintf("%s sample type", prefix), int(sampler.sample_type), int(expected.sample_type))
            check_equal_bool(report, path, fmt.tprintf("%s comparison", prefix), sampler.comparison, expected.comparison)
        }
    }
    if check_equal_int(
        report,
        path,
        fmt.tprintf("%s immediate count", label),
        len(got.immediates),
        len(want.immediates),
    ) {
        for immediate, i in got.immediates {
            expected := want.immediates[i]
            prefix := fmt.tprintf("%s immediate %d", label, i)
            check_equal_int(report, path, fmt.tprintf("%s offset", prefix), int(immediate.offset), int(expected.offset))
            check_equal_int(report, path, fmt.tprintf("%s size", prefix), int(immediate.size_bytes), int(expected.size_bytes))
            check_equal_int(report, path, fmt.tprintf("%s kind", prefix), int(immediate.kind), int(expected.kind))
            check_equal_str(report, path, fmt.tprintf("%s name", prefix), immediate.glsl_name, expected.glsl_name)
        }
    }
}

@(private = "file")
compare_reflection :: proc(
    report: ^Compare_Report,
    path: string,
    m: ^shader.Ir_Module,
    unit: ^shader.Wgsl_Translation_Unit,
    reflection: ^shader.Reflect_Reflection,
    meta: artifact.Metadata,
) {
    // Required language feature bits derived from the module's feature set and
    // lowering-recorded extension requirements.
    expected_features := artifact_language_features(shader.features_from_unit(unit, false))
    for feature in reflection.required_features {
        if mapped, ok := artifact_extension_feature(feature); ok {
            expected_features += {mapped}
        }
    }
    if meta.required_language_features != expected_features {
        record_diff(report, "%s: required_language_features mismatch", path)
    }
    expected_limits := artifact.Validation_Limits {
        max_compute_workgroup_size_x          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_x,
        max_compute_workgroup_size_y          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_y,
        max_compute_workgroup_size_z          = shader.DEFAULT_LIMITS.max_compute_workgroup_size_z,
        max_compute_invocations_per_workgroup = shader.DEFAULT_LIMITS.max_compute_invocations_per_workgroup,
        max_bind_groups                       = shader.DEFAULT_LIMITS.max_bind_groups,
        max_bindings_per_bind_group           = shader.DEFAULT_LIMITS.max_bindings_per_bind_group,
    }
    if meta.validation_limits != expected_limits {
        record_diff(report, "%s: validation_limits mismatch", path)
    }
    if !check_equal_int(report, path, "entry count", len(meta.entries), len(reflection.entry_points)) {
        return
    }
    for entry, i in reflection.entry_points {
        pe := meta.entries[i]
        check_equal_str(report, path, "entry name", pe.name, entry.name)
        stage_ok := false
        #partial switch entry.stage {
        case .Vertex: stage_ok = pe.stage == .Vertex
        case .Fragment: stage_ok = pe.stage == .Fragment
        case .Compute: stage_ok = pe.stage == .Compute
        case .Task: stage_ok = pe.stage == .Task
        case .Mesh: stage_ok = pe.stage == .Mesh
        case .Ray_Generation: stage_ok = pe.stage == .Ray_Generation
        case .Miss: stage_ok = pe.stage == .Miss
        case .Any_Hit: stage_ok = pe.stage == .Any_Hit
        case .Closest_Hit: stage_ok = pe.stage == .Closest_Hit
        }
        if !stage_ok {
            record_diff(report, "%s: entry %s stage mismatch", path, entry.name)
        }
        orig_mesh := mesh_output_details(m, entry)
        if pe.has_mesh_output != orig_mesh.present ||
           (orig_mesh.present && (pe.mesh_output.name != orig_mesh.name ||
            pe.mesh_output.max_vertices != orig_mesh.max_vertices ||
            pe.mesh_output.max_primitives != orig_mesh.max_primitives ||
            pe.mesh_output.has_point_index != orig_mesh.has_point_index)) {
            record_diff(report, "%s: entry %s mesh output mismatch", path, entry.name)
        }
        orig_task := payload_global_details(m, entry.task_payload)
        if pe.has_task_payload != orig_task.present ||
           (orig_task.present && pe.task_payload_name != orig_task.name) {
            record_diff(report, "%s: entry %s task payload mismatch", path, entry.name)
        }
        orig_incoming := payload_global_details(m, entry.incoming_payload)
        if pe.has_incoming_payload != orig_incoming.present ||
           (orig_incoming.present && pe.incoming_payload_name != orig_incoming.name) {
            record_diff(report, "%s: entry %s incoming payload mismatch", path, entry.name)
        }
        if pe.workgroup_size != entry.workgroup_size {
            record_diff(report, "%s: entry %s workgroup mismatch", path, entry.name)
        }
        sub_size, has_sub := entry.subgroup_size.?
        if pe.has_subgroup_size != has_sub || (has_sub && pe.subgroup_size != sub_size) {
            record_diff(report, "%s: entry %s subgroup mismatch", path, entry.name)
        }
        early, has_early := entry.early_depth_test.?
        if pe.has_early_depth_test != has_early {
            record_diff(report, "%s: entry %s early depth presence mismatch", path, entry.name)
        } else if has_early {
            if pe.early_depth_test.force != early.force {
                record_diff(report, "%s: entry %s early depth force mismatch", path, entry.name)
            }
        }
        if len(pe.used_bindings) != len(entry.used_bindings) ||
           len(pe.used_immediates) != len(entry.used_immediates) {
            record_diff(report, "%s: entry %s used index count mismatch", path, entry.name)
        } else {
            for idx, j in entry.used_bindings {
                if pe.used_bindings[j] != idx { record_diff(report, "%s: entry %s used_bindings mismatch", path, entry.name) }
            }
            for idx, j in entry.used_immediates {
                if pe.used_immediates[j] != idx { record_diff(report, "%s: entry %s used_immediates mismatch", path, entry.name) }
            }
        }
        // IO names and resolved bindings.
        for kind_input in 0 ..< 2 {
            ref_vars := entry.inputs if kind_input == 0 else entry.outputs
            pkg_vars := pe.inputs if kind_input == 0 else pe.outputs
            if !check_equal_int(report, path, "io count", len(pkg_vars), len(ref_vars)) { continue }
            for rv, j in ref_vars {
                pv := pkg_vars[j]
                check_equal_str(report, path, "io name", pv.name, rv.name)
                #partial switch b in rv.binding {
                case shader.Ir_Io_Location:
                    if pv.is_builtin || pv.location != b.location || pv.invariant != b.invariant || pv.per_primitive != b.per_primitive {
                        record_diff(report, "%s: io location fields mismatch for %s", path, rv.name)
                    }
                    bs, has_bs := b.blend_src.?
                    if pv.has_blend_src != has_bs || (has_bs && pv.blend_src != bs) {
                        record_diff(report, "%s: io blend_src mismatch for %s", path, rv.name)
                    }
                    interp, has_interp := b.interpolation.?
                    if pv.has_interpolation != has_interp {
                        record_diff(report, "%s: io interpolation presence mismatch for %s", path, rv.name)
                    } else if has_interp {
                        if pv.interpolation.type != artifact_interpolation_type(interp.type) ||
                           pv.interpolation.sampling != artifact_interpolation_sampling(interp.sampling) {
                            record_diff(report, "%s: io interpolation mismatch for %s", path, rv.name)
                        }
                    }
                case shader.Ir_Io_Builtin:
                    if !pv.is_builtin || pv.invariant != b.invariant {
                        record_diff(report, "%s: io builtin flags mismatch for %s", path, rv.name)
                    }
                    mapped, ok := artifact_builtin(b.builtin)
                    if !ok || pv.builtin != mapped {
                        record_diff(report, "%s: io builtin identity mismatch for %s", path, rv.name)
                    }
                }
            }
        }
    }
    if !check_equal_int(report, path, "binding count", len(meta.bindings), len(reflection.bindings)) { return }
    for rb, i in reflection.bindings {
        pb := meta.bindings[i]
        check_equal_str(report, path, "binding name", pb.name, rb.name)
        if pb.group != rb.group || pb.binding != rb.binding {
            record_diff(report, "%s: binding %s group/binding mismatch", path, rb.name)
        }
        want_kind, kind_ok := artifact_resource_kind(rb.kind)
        want_space, space_ok := artifact_address_space(rb.address_space)
        if !kind_ok || pb.kind != want_kind { record_diff(report, "%s: binding %s kind mismatch", path, rb.name) }
        if !space_ok || pb.address_space != want_space { record_diff(report, "%s: binding %s address space mismatch", path, rb.name) }
        if pb.access != artifact_access(rb.access) { record_diff(report, "%s: binding %s access mismatch", path, rb.name) }
        if pb.layout.size != rb.layout.size || pb.layout.align != rb.layout.align {
            record_diff(report, "%s: binding %s layout mismatch", path, rb.name)
        }
        ms, has_ms := rb.min_binding_size.?
        if pb.has_min_binding_size != has_ms || (has_ms && pb.min_binding_size != ms) {
            record_diff(report, "%s: binding %s min size mismatch", path, rb.name)
        }
        sorted, has_size := rb.binding_array_size.?
        if pb.is_binding_array != rb.is_binding_array || pb.has_binding_array_size != has_size ||
           (has_size && pb.binding_array_size != sorted) {
            record_diff(report, "%s: binding %s array mismatch", path, rb.name)
        }
        if img, has := rb.image.?; has {
            if !pb.has_image || pb.image.class != artifact_image_class(img.class) ||
               pb.image.dimension != artifact_dimension(img.dimension) ||
               pb.image.scalar != artifact_scalar_kind(img.scalar) ||
               pb.image.format != artifact_format(img.format) ||
               pb.image.access != artifact_access(img.access) {
                record_diff(report, "%s: binding %s image mismatch", path, rb.name)
            }
        } else if pb.has_image {
            record_diff(report, "%s: binding %s unexpected image", path, rb.name)
        }
        if st, has := rb.storage_texture.?; has {
            if !pb.has_storage_texture ||
               pb.storage_texture.access != artifact_access(st.access) ||
               pb.storage_texture.format != artifact_format(st.format) ||
               pb.storage_texture.dimension != artifact_dimension(st.dimension) {
                record_diff(report, "%s: binding %s storage texture mismatch", path, rb.name)
            }
        } else if pb.has_storage_texture {
            record_diff(report, "%s: binding %s unexpected storage texture", path, rb.name)
        }
        if sm, has := rb.sampler.?; has {
            if !pb.has_sampler || pb.sampler_comparison != sm.comparison {
                record_diff(report, "%s: binding %s sampler mismatch", path, rb.name)
            }
        } else if pb.has_sampler {
            record_diff(report, "%s: binding %s unexpected sampler", path, rb.name)
        }
    }
    if !check_equal_int(report, path, "immediate count", len(meta.immediates), len(reflection.immediates)) {
        return
    }
    for ri, i in reflection.immediates {
        pi := meta.immediates[i]
        check_equal_str(report, path, "immediate name", pi.name, ri.name)
        if pi.layout.size != ri.layout.size || pi.layout.align != ri.layout.align {
            record_diff(report, "%s: immediate %s layout mismatch", path, ri.name)
        }
    }
    if !check_equal_int(report, path, "override count", len(meta.overrides), len(reflection.overrides)) {
        return
    }
    for ro, i in reflection.overrides {
        po := meta.overrides[i]
        check_equal_str(report, path, "override name", po.name, ro.name)
        if po.layout.size != ro.layout.size || po.layout.align != ro.layout.align ||
           po.vector_size != ro.vector_size {
            record_diff(report, "%s: override %s shape mismatch", path, ro.name)
        }
        rid, has_id := ro.id.?
        if po.has_id != has_id || (has_id && po.id != rid) {
            record_diff(report, "%s: override %s id mismatch", path, ro.name)
        }
        if scalar, has_scalar := ro.scalar_kind.?; !has_scalar || po.scalar_kind != artifact_scalar_kind(scalar) {
            record_diff(report, "%s: override %s scalar kind mismatch", path, ro.name)
        }
        if po.has_default != ro.has_default {
            record_diff(report, "%s: override %s has_default mismatch", path, ro.name)
        }
        _, has_const_default := ro.default_const.?
        if po.has_const_default != has_const_default {
            record_diff(report, "%s: override %s constant default presence mismatch", path, ro.name)
        }
        if len(po.spec_ids) != len(ro.spec_ids) {
            record_diff(report, "%s: override %s spec id count mismatch", path, ro.name)
        } else {
            for id, j in ro.spec_ids {
                if po.spec_ids[j] != id {
                    record_diff(report, "%s: override %s spec id mismatch", path, ro.name)
                }
            }
        }
    }
}

@(private = "file")
maybe_u32_equal :: proc(a, b: Maybe(u32)) -> bool {
    av, aok := a.?
    bv, bok := b.?
    return aok == bok && (!aok || av == bv)
}

@(private = "file")
Mesh_Output_Details :: struct {
    present:        bool,
    name:           string,
    max_vertices:   u32,
    max_primitives: u32,
    has_point_index: bool,
}

@(private = "file")
mesh_output_details :: proc(
    m: ^shader.Ir_Module,
    entry: shader.Reflect_Entry_Point_Info,
) -> Mesh_Output_Details {
    handle, has := entry.mesh_output.?
    if !has || m == nil || int(handle) >= len(m.globals) {
        return {}
    }
    g := m.globals[int(handle)]
    out := Mesh_Output_Details{present = true, name = g.name}
    st, is_struct := shader.ir_type_get(m, g.ty).inner.(shader.Ir_Struct_Type)
    if !is_struct {
        return out
    }
    for member in st.members {
        binding, has_binding := member.binding.?
        if !has_binding {
            continue
        }
        builtin, is_builtin := binding.(shader.Ir_Io_Builtin)
        if !is_builtin {
            continue
        }
        #partial switch builtin.builtin {
        case .Vertices:
            arr, is_arr := shader.ir_type_get(m, member.ty).inner.(shader.Ir_Array_Type)
            if is_arr {
                if count, is_const := arr.size.(shader.Ir_Array_Const); is_const {
                    out.max_vertices = count.count
                }
            }
        case .Primitives:
            arr, is_arr := shader.ir_type_get(m, member.ty).inner.(shader.Ir_Array_Type)
            if !is_arr {
                continue
            }
            if count, is_const := arr.size.(shader.Ir_Array_Const); is_const {
                out.max_primitives = count.count
            }
            if primitive_st, primitive_ok := shader.ir_type_get(m, arr.base).inner.(shader.Ir_Struct_Type);
               primitive_ok {
                for primitive_member in primitive_st.members {
                    p_binding, p_has := primitive_member.binding.?
                    if !p_has {
                        continue
                    }
                    p_builtin, p_is := p_binding.(shader.Ir_Io_Builtin)
                    if p_is && p_builtin.builtin == .Point_Index {
                        out.has_point_index = true
                    }
                }
            }
        }
    }
    return out
}

@(private = "file")
Payload_Global_Details :: struct {
    present:       bool,
    name:          string,
    address_space: shader.Ir_Address_Space,
}

@(private = "file")
payload_global_details :: proc(
    m: ^shader.Ir_Module,
    handle: Maybe(shader.Ir_Global_Handle),
) -> Payload_Global_Details {
    h, has := handle.?
    if !has || m == nil || int(h) >= len(m.globals) {
        return {}
    }
    g := m.globals[int(h)]
    return Payload_Global_Details {
        present       = true,
        name          = g.name,
        address_space = g.address_space,
    }
}

@(private = "file")
const_values_equal :: proc(a, b: shader.Ir_Const_Value) -> bool {
    #partial switch av in a {
    case shader.Ir_Const_Zero:
        _, ok := b.(shader.Ir_Const_Zero)
        return ok
    case shader.Ir_Const_Scalar:
        bv, ok := b.(shader.Ir_Const_Scalar)
        if !ok {
            return false
        }
        #partial switch as in av.value {
        case bool:
            bs, sok := bv.value.(bool)
            return sok && as == bs
        case i32:
            bs, sok := bv.value.(i32)
            return sok && as == bs
        case u32:
            bs, sok := bv.value.(u32)
            return sok && as == bs
        case f32:
            bs, sok := bv.value.(f32)
            return sok && as == bs
        case f16:
            bs, sok := bv.value.(f16)
            return sok && as == bs
        case i64:
            bs, sok := bv.value.(i64)
            return sok && as == bs
        case u64:
            bs, sok := bv.value.(u64)
            return sok && as == bs
        case f64:
            bs, sok := bv.value.(f64)
            return sok && as == bs
        }
        return false
    case shader.Ir_Const_Composite:
        bv, ok := b.(shader.Ir_Const_Composite)
        if !ok || len(av.components) != len(bv.components) {
            return false
        }
        for child, i in av.components {
            if !const_values_equal(child, bv.components[i]) {
                return false
            }
        }
        return true
    }
    return false
}

@(private = "file")
compare_converted_io :: proc(
    report: ^Compare_Report,
    path, label: string,
    orig_module: ^shader.Ir_Module,
    orig: shader.Reflect_Io_Info,
    conv_module: ^shader.Ir_Module,
    conv: shader.Reflect_Io_Info,
) {
    check_equal_str(report, path, label, conv.name, orig.name)
    per_vertex := false
    if loc, ok := orig.binding.(shader.Ir_Io_Location); ok {
        if interp, has := loc.interpolation.?; has {
            per_vertex = interp.type == .Per_Vertex
        }
    }
    orig_ty, orig_array, orig_ok := gpu.shader_io_type_from_ir(orig_module, orig.ty, per_vertex)
    conv_ty, conv_array, conv_ok := gpu.shader_io_type_from_ir(conv_module, conv.ty, per_vertex)
    if !orig_ok || !conv_ok || orig_ty != conv_ty || orig_array != conv_array {
        record_diff(report, "%s: IO type mismatch for %s", path, orig.name)
    }
    #partial switch ob in orig.binding {
    case shader.Ir_Io_Location:
        cb, ok := conv.binding.(shader.Ir_Io_Location)
        if !ok ||
           cb.location != ob.location ||
           cb.invariant != ob.invariant ||
           cb.per_primitive != ob.per_primitive ||
           !maybe_u32_equal(cb.blend_src, ob.blend_src) {
            record_diff(report, "%s: IO location fields mismatch for %s", path, orig.name)
        }
        oi, oh := ob.interpolation.?
        ci, ch := cb.interpolation.?
        if oh != ch || (oh && oi != ci) {
            record_diff(report, "%s: IO interpolation mismatch for %s", path, orig.name)
        }
    case shader.Ir_Io_Builtin:
        cb, ok := conv.binding.(shader.Ir_Io_Builtin)
        if !ok ||
           cb.builtin != ob.builtin ||
           cb.invariant != ob.invariant ||
           cb.depth_mode != ob.depth_mode {
            record_diff(report, "%s: IO builtin fields mismatch for %s", path, orig.name)
        }
    }
}

@(private = "file")
compare_converted_reflection :: proc(
    report: ^Compare_Report,
    path: string,
    orig_module: ^shader.Ir_Module,
    orig: ^shader.Reflect_Reflection,
    conv: ^shader.Reflect_Reflection,
) {
    if conv == nil || conv.module == nil {
        record_diff(report, "%s: converted reflection has no module", path)
        return
    }
    if conv.required_features != orig.required_features {
        record_diff(
            report,
            "%s: required_features mismatch: got %v want %v",
            path,
            conv.required_features,
            orig.required_features,
        )
    }

    if !check_equal_int(report, path, "roundtrip entry count", len(conv.entry_points), len(orig.entry_points)) {
        return
    }
    for orig_entry, i in orig.entry_points {
        conv_entry := conv.entry_points[i]
        check_equal_str(
            report,
            path,
            fmt.tprintf("entry %s name", orig_entry.name),
            conv_entry.name,
            orig_entry.name,
        )
        if conv_entry.stage != orig_entry.stage {
            record_diff(report, "%s: %s stage mismatch", path, orig_entry.name)
        }
        if conv_entry.workgroup_size != orig_entry.workgroup_size {
            record_diff(report, "%s: %s workgroup mismatch", path, orig_entry.name)
        }
        if !maybe_u32_equal(conv_entry.subgroup_size, orig_entry.subgroup_size) {
            record_diff(report, "%s: %s subgroup size mismatch", path, orig_entry.name)
        }
        _, orig_sub_expr := orig_entry.subgroup_size_expr.?
        _, conv_sub_expr := conv_entry.subgroup_size_expr.?
        if orig_sub_expr || conv_sub_expr {
            record_diff(report, "%s: %s subgroup expression mismatch", path, orig_entry.name)
        }
        for dim in 0 ..< 3 {
            _, orig_we := orig_entry.workgroup_size_exprs[dim].?
            _, conv_we := conv_entry.workgroup_size_exprs[dim].?
            if orig_we || conv_we {
                record_diff(report, "%s: %s workgroup size expression mismatch", path, orig_entry.name)
            }
        }
        orig_early, orig_has_early := orig_entry.early_depth_test.?
        conv_early, conv_has_early := conv_entry.early_depth_test.?
        if orig_has_early != conv_has_early ||
           (orig_has_early && orig_early != conv_early) {
            record_diff(report, "%s: %s early depth mismatch", path, orig_entry.name)
        }
        orig_mesh := mesh_output_details(orig_module, orig_entry)
        conv_mesh := mesh_output_details(conv.module, conv_entry)
        if orig_mesh != conv_mesh {
            record_diff(report, "%s: %s mesh output mismatch", path, orig_entry.name)
        }
        orig_task := payload_global_details(orig_module, orig_entry.task_payload)
        conv_task := payload_global_details(conv.module, conv_entry.task_payload)
        if orig_task != conv_task {
            record_diff(report, "%s: %s task payload mismatch", path, orig_entry.name)
        }
        orig_incoming := payload_global_details(orig_module, orig_entry.incoming_payload)
        conv_incoming := payload_global_details(conv.module, conv_entry.incoming_payload)
        if orig_incoming != conv_incoming {
            record_diff(report, "%s: %s incoming payload mismatch", path, orig_entry.name)
        }
        if len(conv_entry.used_bindings) != len(orig_entry.used_bindings) ||
           len(conv_entry.used_immediates) != len(orig_entry.used_immediates) {
            record_diff(report, "%s: %s used index count mismatch", path, orig_entry.name)
        } else {
            for idx, j in orig_entry.used_bindings {
                if conv_entry.used_bindings[j] != idx {
                    record_diff(report, "%s: %s used_bindings mismatch", path, orig_entry.name)
                }
            }
            for idx, j in orig_entry.used_immediates {
                if conv_entry.used_immediates[j] != idx {
                    record_diff(report, "%s: %s used_immediates mismatch", path, orig_entry.name)
                }
            }
        }
        for kind_input in 0 ..< 2 {
            orig_vars := orig_entry.inputs if kind_input == 0 else orig_entry.outputs
            conv_vars := conv_entry.inputs if kind_input == 0 else conv_entry.outputs
            kind_label := "input" if kind_input == 0 else "output"
            if !check_equal_int(report, path, fmt.tprintf("%s %s io count", orig_entry.name, kind_label), len(conv_vars), len(orig_vars)) {
                continue
            }
            for orig_var, j in orig_vars {
                compare_converted_io(
                    report,
                    path,
                    fmt.tprintf("%s %s", orig_entry.name, kind_label),
                    orig_module,
                    orig_var,
                    conv.module,
                    conv_vars[j],
                )
            }
        }
    }

    if !check_equal_int(report, path, "roundtrip binding count", len(conv.bindings), len(orig.bindings)) {
        return
    }
    for orig_binding, i in orig.bindings {
        conv_binding := conv.bindings[i]
        name := orig_binding.name
        check_equal_str(report, path, "roundtrip binding name", conv_binding.name, name)
        if conv_binding.group != orig_binding.group ||
           conv_binding.binding != orig_binding.binding ||
           conv_binding.kind != orig_binding.kind ||
           conv_binding.address_space != orig_binding.address_space ||
           conv_binding.access != orig_binding.access ||
           conv_binding.layout != orig_binding.layout ||
           conv_binding.is_binding_array != orig_binding.is_binding_array {
            record_diff(report, "%s: binding %s metadata mismatch", path, name)
        }
        if !maybe_u32_equal(conv_binding.min_binding_size, orig_binding.min_binding_size) ||
           !maybe_u32_equal(conv_binding.binding_array_size, orig_binding.binding_array_size) {
            record_diff(report, "%s: binding %s size metadata mismatch", path, name)
        }
        orig_override, orig_has_override := orig_binding.array_size_override.?
        conv_override, conv_has_override := conv_binding.array_size_override.?
        if orig_has_override != conv_has_override ||
           (orig_has_override && u32(orig_override) != u32(conv_override)) {
            record_diff(report, "%s: binding %s array override mismatch", path, name)
        }
        orig_image, orig_has_image := orig_binding.image.?
        conv_image, conv_has_image := conv_binding.image.?
        if orig_has_image != conv_has_image ||
           (orig_has_image && orig_image != conv_image) {
            record_diff(report, "%s: binding %s image mismatch", path, name)
        }
        orig_storage, orig_has_storage := orig_binding.storage_texture.?
        conv_storage, conv_has_storage := conv_binding.storage_texture.?
        if orig_has_storage != conv_has_storage ||
           (orig_has_storage && orig_storage != conv_storage) {
            record_diff(report, "%s: binding %s storage texture mismatch", path, name)
        }
        orig_sampler, orig_has_sampler := orig_binding.sampler.?
        conv_sampler, conv_has_sampler := conv_binding.sampler.?
        if orig_has_sampler != conv_has_sampler ||
           (orig_has_sampler && orig_sampler != conv_sampler) {
            record_diff(report, "%s: binding %s sampler mismatch", path, name)
        }
    }

    if !check_equal_int(report, path, "roundtrip immediate count", len(conv.immediates), len(orig.immediates)) {
        return
    }
    for orig_immediate, i in orig.immediates {
        conv_immediate := conv.immediates[i]
        check_equal_str(report, path, "roundtrip immediate name", conv_immediate.name, orig_immediate.name)
        if conv_immediate.layout != orig_immediate.layout {
            record_diff(report, "%s: immediate %s layout mismatch", path, orig_immediate.name)
        }
    }

    if !check_equal_int(report, path, "roundtrip override count", len(conv.overrides), len(orig.overrides)) {
        return
    }
    for orig_override, i in orig.overrides {
        conv_override := conv.overrides[i]
        name := orig_override.name
        check_equal_str(report, path, "roundtrip override name", conv_override.name, name)
        if !maybe_u32_equal(conv_override.id, orig_override.id) ||
           conv_override.layout != orig_override.layout ||
           !maybe_scalar_equal(conv_override.scalar_kind, orig_override.scalar_kind) ||
           conv_override.vector_size != orig_override.vector_size ||
           conv_override.has_default != orig_override.has_default {
            record_diff(report, "%s: override %s metadata mismatch", path, name)
        }
        orig_default, orig_has_default := orig_override.default_const.?
        conv_default, conv_has_default := conv_override.default_const.?
        if orig_has_default != conv_has_default ||
           (orig_has_default && !const_values_equal(orig_default, conv_default)) {
            record_diff(report, "%s: override %s default value mismatch", path, name)
        }
        if len(conv_override.spec_ids) != len(orig_override.spec_ids) {
            record_diff(report, "%s: override %s spec id count mismatch", path, name)
        } else {
            for id, j in orig_override.spec_ids {
                if conv_override.spec_ids[j] != id {
                    record_diff(report, "%s: override %s spec id mismatch", path, name)
                }
            }
        }
    }
}

@(private = "file")
maybe_scalar_equal :: proc(a, b: Maybe(shader.Ir_Scalar_Kind)) -> bool {
    av, aok := a.?
    bv, bok := b.?
    return aok == bok && (!aok || av == bv)
}

@(private = "file")
compare_roundtrip_one :: proc(report: ^Compare_Report, path: string) {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: read failed", path, allocator = context.allocator))
        return
    }
    defer delete(data, context.allocator)
    src := string(data)

    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: parse failed", path, allocator = context.allocator))
        return
    }
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: lower failed", path, allocator = context.allocator))
        return
    }
    checked := shader.valid_module(lowered.module, shader.Valid_Options {
        features = features_from_unit(parsed.unit),
    })
    defer shader.valid_result_destroy(&checked)
    if !shader.valid_result_ok(&checked) {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: validation failed", path, allocator = context.allocator))
        return
    }
    orig_reflection := shader.reflect_module(lowered.module, context.allocator)
    defer shader.reflect_destroy(orig_reflection)

    pkg, err := build_package_bytes(
        path,
        Package_Options{spirv = true, no_wgsl = true},
        context.allocator,
    )
    if len(err) > 0 {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: %s", path, err, allocator = context.allocator))
        delete(err, context.allocator)
        return
    }
    defer delete(pkg, context.allocator)
    decoded: artifact.Decoded_Package
    derr := artifact.decode_package(pkg, context.allocator, &decoded)
    if derr != "" {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: decode failed: %s", path, derr, allocator = context.allocator))
        return
    }
    defer artifact.package_destroy(&decoded)
    converted, conv_ok := gpu.shader_package_build_reflection(decoded.metadata, context.allocator)
    if !conv_ok {
        append(&report.failed, fmt.aprintf("%s [vulkan-package]: conversion failed", path, allocator = context.allocator))
        return
    }
    defer gpu.shader_package_reflection_destroy(&converted)
    compare_converted_reflection(
        report,
        path,
        lowered.module,
        orig_reflection,
        converted.reflection,
    )
    report.packages_ok += 1
}

@(private = "file")
collect_shader_paths :: proc() -> [dynamic]string {
    paths := make([dynamic]string, context.allocator)
    for root in ([]string{"examples", "tests"}) {
        walker := os.walker_create(root)
        for info in os.walker_walk(&walker) {
            if _, werr := os.walker_error(&walker); werr != nil {
                continue
            }
            full := info.fullpath
            if strings.contains(full, "\\temp\\") || strings.contains(full, "/temp/") ||
               strings.contains(full, "\\build\\") || strings.contains(full, "/build/") ||
               strings.contains(full, "testdata") {
                continue
            }
            if info.type != .Regular || !strings.has_suffix(info.name, ".wgsl") {
                continue
            }
            append(&paths, strings.clone(full, context.allocator))
        }
        os.walker_destroy(&walker)
    }
    return paths
}

@(test)
test_package_reflection_roundtrip :: proc(t: ^testing.T) {
    report: Compare_Report
    report.failed.allocator = context.allocator
    report.diffs.allocator = context.allocator
    defer {
        for line in report.failed {
            delete(line, context.allocator)
        }
        delete(report.failed)
        for line in report.diffs {
            delete(line, context.allocator)
        }
        delete(report.diffs)
    }

    paths := collect_shader_paths()
    defer {
        for path in paths {
            delete(path, context.allocator)
        }
        delete(paths)
    }

    for path in paths {
        report.files += 1
        compare_roundtrip_one(&report, path)
    }

    fmt.printfln(
        "PACKAGE-ROUNDTRIP files=%d packages_ok=%d failed=%d mismatches=%d",
        report.files,
        report.packages_ok,
        len(report.failed),
        len(report.diffs),
    )
    for line in report.failed {
        fmt.printfln("PACKAGE-ROUNDTRIP-FAIL %s", line)
    }
    for line in report.diffs {
        fmt.printfln("PACKAGE-ROUNDTRIP-DIFF %s", line)
    }
    testing.expectf(t, len(report.diffs) == 0, "%d round-trip mismatches reported", len(report.diffs))
}

@(private = "file")
compare_one_shader :: proc(report: ^Compare_Report, path: string) {
    data, read_err := os.read_entire_file(path, context.allocator)
    if read_err != nil {
        append(&report.failed, fmt.aprintf("%s: read failed", path, allocator = context.allocator))
        return
    }
    defer delete(data, context.allocator)
    src := string(data)

    parsed := shader.wgsl_parse(src)
    defer shader.wgsl_parse_result_destroy(&parsed)
    if !shader.wgsl_parse_ok(&parsed) {
        append(&report.failed, fmt.aprintf("%s: parse failed", path, allocator = context.allocator))
        return
    }
    lowered := shader.lower_module(parsed.unit, src)
    defer shader.lower_result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        append(&report.failed, fmt.aprintf("%s: lower failed", path, allocator = context.allocator))
        return
    }
    checked := shader.valid_module(lowered.module, shader.Valid_Options{features = features_from_unit(parsed.unit)})
    defer shader.valid_result_destroy(&checked)
    if !shader.valid_result_ok(&checked) {
        append(&report.failed, fmt.aprintf("%s: validation failed", path, allocator = context.allocator))
        return
    }
    reflection := shader.reflect_module(lowered.module, context.temp_allocator)
    defer shader.reflect_destroy(reflection)

    // --- Vulkan package ---
    vulkan_pkg, err := build_package_bytes(
        path,
        Package_Options{spirv = true, no_wgsl = true},
        context.allocator,
    )
    if len(err) > 0 {
        append(&report.failed, fmt.aprintf("%s [vulkan]: %s", path, err, allocator = context.allocator))
        delete(err, context.allocator)
    } else {
        defer delete(vulkan_pkg, context.allocator)
        decoded: artifact.Decoded_Package
        derr := artifact.decode_package(vulkan_pkg, context.allocator, &decoded)
        if derr != "" {
            append(&report.failed, fmt.aprintf("%s [vulkan]: decode failed: %s", path, derr, allocator = context.allocator))
        } else {
            defer artifact.package_destroy(&decoded)
            compare_reflection(report, path, lowered.module, parsed.unit, reflection, decoded.metadata)
            report.packages_ok += 1
        }
    }

    // --- D3D11 package metadata vs HLSL output ---
    hlsl_pkg, herr := build_package_bytes(
        path,
        Package_Options{hlsl = true, no_wgsl = true},
        context.allocator,
    )
    if len(herr) > 0 {
        append(&report.failed, fmt.aprintf("%s [d3d11]: %s", path, herr, allocator = context.allocator))
        delete(herr, context.allocator)
    } else {
        defer delete(hlsl_pkg, context.allocator)
        decoded: artifact.Decoded_Package
        derr := artifact.decode_package(hlsl_pkg, context.allocator, &decoded)
        if derr != "" {
            append(&report.failed, fmt.aprintf("%s [d3d11]: decode failed: %s", path, derr, allocator = context.allocator))
        } else {
            defer artifact.package_destroy(&decoded)
            compare_reflection(report, path, lowered.module, parsed.unit, reflection, decoded.metadata)
            actual := shader.hlsl_compile(lowered.module, shader.Hlsl_Options{})
            defer shader.hlsl_result_destroy(&actual)
            if shader.hlsl_result_ok(&actual) {
                for output in actual.outputs {
                    idx := -1
                    for meta_entry, mi in decoded.metadata.entries {
                        if meta_entry.name == output.entry_point {
                            idx = mi
                            break
                        }
                    }
                    if idx < 0 {
                        record_diff(
                            report,
                            "%s: D3D11 entry %s missing from package",
                            path,
                            output.entry_point,
                        )
                        continue
                    }
                    pkg_entry := decoded.metadata.entries[idx]
                    if !pkg_entry.has_d3d11 {
                        record_diff(
                            report,
                            "%s: D3D11 entry %s has no D3D11 metadata",
                            path,
                            output.entry_point,
                        )
                        continue
                    }
                    compare_d3d11_metadata(
                        report,
                        path,
                        fmt.tprintf("D3D11 entry '%s'", output.entry_point),
                        pkg_entry.d3d11,
                        output.metadata,
                    )
                    cfg_ok := false
                    for payload in decoded.metadata.payloads {
                        if payload.section_index < 1 ||
                           int(payload.section_index) >= len(decoded.sections) {
                            continue
                        }
                        if payload.backend != .D3D11 ||
                           payload.entry_index != u32(idx) ||
                           decoded.sections[payload.section_index].kind != .Hlsl {
                            continue
                        }
                        cfg, is_cfg := payload.config.(artifact.D3D_Compiler_Config)
                        if !is_cfg {
                            continue
                        }
                        cfg_ok = true
                        compare_d3d_config(
                            report,
                            path,
                            fmt.tprintf("D3D11 entry '%s' payload", output.entry_point),
                            cfg,
                            output.stage,
                        )
                        break
                    }
                    if !cfg_ok {
                        record_diff(
                            report,
                            "%s: D3D11 entry %s missing HLSL payload config",
                            path,
                            output.entry_point,
                        )
                    }
                }
            } else {
                append(&report.failed, fmt.aprintf("%s [d3d11]: HLSL compile failed", path, allocator = context.allocator))
            }
            report.packages_ok += 1
        }
    }

    // --- GL package metadata vs GLSL output ---
    gl_pkg, gerr := build_package_bytes(
        path,
        Package_Options{glsl = true, glsl_target = .OpenGL_4_5, no_wgsl = true},
        context.allocator,
    )
    if len(gerr) > 0 {
        append(&report.failed, fmt.aprintf("%s [gl]: %s", path, gerr, allocator = context.allocator))
        delete(gerr, context.allocator)
    } else {
        defer delete(gl_pkg, context.allocator)
        decoded: artifact.Decoded_Package
        derr := artifact.decode_package(gl_pkg, context.allocator, &decoded)
        if derr != "" {
            append(&report.failed, fmt.aprintf("%s [gl]: decode failed: %s", path, derr, allocator = context.allocator))
        } else {
            defer artifact.package_destroy(&decoded)
            compare_reflection(report, path, lowered.module, parsed.unit, reflection, decoded.metadata)
            actual := shader.glsl_compile(lowered.module, shader.Glsl_Options{target = .OpenGL_4_5})
            defer shader.glsl_result_destroy(&actual)
            if shader.glsl_result_ok(&actual) {
                for output in actual.outputs {
                    idx := -1
                    for meta_entry, mi in decoded.metadata.entries {
                        if meta_entry.name == output.entry_point {
                            idx = mi
                            break
                        }
                    }
                    if idx < 0 {
                        record_diff(
                            report,
                            "%s: GL entry %s missing from package",
                            path,
                            output.entry_point,
                        )
                        continue
                    }
                    pkg_entry := decoded.metadata.entries[idx]
                    if !pkg_entry.has_gl {
                        record_diff(
                            report,
                            "%s: GL entry %s has no GL metadata",
                            path,
                            output.entry_point,
                        )
                        continue
                    }
                    compare_gl_metadata(
                        report,
                        path,
                        fmt.tprintf("GL entry '%s'", output.entry_point),
                        pkg_entry.gl,
                        output.metadata,
                    )
                    cfg_ok := false
                    for payload in decoded.metadata.payloads {
                        if payload.section_index < 1 ||
                           int(payload.section_index) >= len(decoded.sections) {
                            continue
                        }
                        if payload.backend != .GL ||
                           payload.entry_index != u32(idx) ||
                           decoded.sections[payload.section_index].kind != .Glsl {
                            continue
                        }
                        cfg, is_cfg := payload.config.(artifact.Glsl_Config)
                        if !is_cfg {
                            continue
                        }
                        cfg_ok = true
                        check_equal_int(
                            report,
                            path,
                            fmt.tprintf("GL entry '%s' payload target", output.entry_point),
                            int(cfg.target),
                            int(artifact.GLSL_Target.Gl_4_5),
                        )
                        break
                    }
                    if !cfg_ok {
                        record_diff(
                            report,
                            "%s: GL entry %s missing GLSL payload config",
                            path,
                            output.entry_point,
                        )
                    }
                }
            } else {
                append(&report.failed, fmt.aprintf("%s [gl]: GLSL compile failed", path, allocator = context.allocator))
            }
            report.packages_ok += 1
        }
    }
}

@(test)
test_package_metadata_matches_outputs_and_reflection :: proc(t: ^testing.T) {
    report: Compare_Report
    report.failed.allocator = context.allocator
    report.diffs.allocator = context.allocator
    defer {
        for line in report.failed { delete(line, context.allocator) }
        delete(report.failed)
        for line in report.diffs { delete(line, context.allocator) }
        delete(report.diffs)
    }

    paths := make([dynamic]string, context.allocator)
    defer {
        for p in paths { delete(p, context.allocator) }
        delete(paths)
    }
    for root in ([]string{"examples", "tests"}) {
        walker := os.walker_create(root)
        for info in os.walker_walk(&walker) {
            if _, werr := os.walker_error(&walker); werr != nil {
                continue
            }
            full := info.fullpath
            if strings.contains(full, "\\temp\\") || strings.contains(full, "/temp/") ||
               strings.contains(full, "\\build\\") || strings.contains(full, "/build/") ||
               strings.contains(full, "testdata") {
                continue
            }
            if info.type != .Regular || !strings.has_suffix(info.name, ".wgsl") {
                continue
            }
            append(&paths, strings.clone(full, context.allocator))
        }
        os.walker_destroy(&walker)
    }

    for path in paths {
        report.files += 1
        compare_one_shader(&report, path)
    }

    fmt.printfln(
        "PACKAGE-COMPARE files=%d packages_ok=%d failed=%d metadata_diffs=%d",
        report.files,
        report.packages_ok,
        len(report.failed),
        len(report.diffs),
    )
    for line in report.failed {
        fmt.printfln("PACKAGE-COMPARE-FAIL %s", line)
    }
    for line in report.diffs {
        fmt.printfln("PACKAGE-COMPARE-DIFF %s", line)
    }
    testing.expectf(t, len(report.diffs) == 0, "%d metadata differences reported", len(report.diffs))
}



@(private = "file")
compare_package_u32_le :: proc(data: []u8, offset: int) -> (value: u32, ok: bool) {
    if offset < 0 || offset + 4 > len(data) {
        return 0, false
    }
    value =
        u32(data[offset]) |
        (u32(data[offset + 1]) << 8) |
        (u32(data[offset + 2]) << 16) |
        (u32(data[offset + 3]) << 24)
    return value, true
}

@(private = "file")
compare_dxbc_program :: proc(data: []u8) -> (shader_type: u16, major: u8, ok: bool) {
    if len(data) < 36 || string(data[:4]) != "DXBC" {
        return 0, 0, false
    }
    chunk_count, count_ok := compare_package_u32_le(data, 28)
    if !count_ok || chunk_count == 0 || chunk_count > 64 {
        return 0, 0, false
    }
    for i in 0 ..< int(chunk_count) {
        chunk_offset, offset_ok := compare_package_u32_le(data, 32 + i * 4)
        if !offset_ok || int(chunk_offset) + 8 > len(data) {
            continue
        }
        chunk_id := string(data[int(chunk_offset) : int(chunk_offset) + 4])
        if chunk_id != "SHDR" && chunk_id != "SHEX" {
            continue
        }
        token, token_ok := compare_package_u32_le(data, int(chunk_offset) + 8)
        if !token_ok {
            return 0, 0, false
        }
        return u16((token >> 16) & 0xFFFF), u8((token >> 4) & 0xF), true
    }
    return 0, 0, false
}

@(private = "file")
compare_expected_d3d_profile :: proc(stage: artifact.Stage) -> string {
    switch stage {
    case .Vertex:
        return "vs_5_0"
    case .Fragment:
        return "ps_5_0"
    case .Compute:
        return "cs_5_0"
    case .None, .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        return ""
    }
    return ""
}

@(private = "file")
compare_expected_dxbc_type :: proc(stage: artifact.Stage) -> (u16, bool) {
    switch stage {
    case .Vertex:
        return 1, true
    case .Fragment:
        return 0, true
    case .Compute:
        return 5, true
    case .None, .Task, .Mesh, .Ray_Generation, .Miss, .Any_Hit, .Closest_Hit:
        return 0, false
    }
    return 0, false
}

@(test)
test_package_files_metadata_matches_payload_headers :: proc(t: ^testing.T) {
    package_count := 0
    dxbc_count := 0
    spirv_count := 0
    compute_dxbc_count := 0

    walker := os.walker_create("examples")
    defer os.walker_destroy(&walker)
    for info in os.walker_walk(&walker) {
        if _, werr := os.walker_error(&walker); werr != nil {
            continue
        }
        full := info.fullpath
        if strings.contains(full, "\\temp\\") || strings.contains(full, "/temp/") ||
           strings.contains(full, "\\build\\") || strings.contains(full, "/build/") ||
           strings.contains(full, "testdata") {
            continue
        }
        if info.type != .Regular || !strings.has_suffix(info.name, ".odsp") {
            continue
        }
        package_count += 1
        data, read_err := os.read_entire_file(full, context.allocator)
        if read_err != nil {
            testing.expectf(t, false, "%s: read failed", full)
            continue
        }
        decoded: artifact.Decoded_Package
        derr := artifact.decode_package(data, context.allocator, &decoded)
        if derr != "" {
            testing.expectf(t, false, "%s: decode failed: %s", full, derr)
            delete(data, context.allocator)
            continue
        }
        defer delete(data, context.allocator)

        for record in decoded.metadata.payloads {
            if record.backend != .D3D11 && record.backend != .Vulkan {
                continue
            }
            index := int(record.section_index)
            if index <= 0 || index >= len(decoded.sections) {
                continue
            }
            section := decoded.sections[index]
            switch section.kind {
            case .Dxbc, .Hlsl:
                config, config_ok := record.config.(artifact.D3D_Compiler_Config)
                testing.expectf(t, config_ok, "%s: D3D payload has no D3D config", full)
                if !config_ok {
                    continue
                }
                entry := decoded.metadata.entries[int(record.entry_index)]
                want_profile := compare_expected_d3d_profile(entry.stage)
                testing.expectf(
                    t,
                    len(want_profile) > 0,
                    "%s: entry %s has unsupported D3D stage %v",
                    full,
                    entry.name,
                    entry.stage,
                )
                testing.expectf(
                    t,
                    config.profile == want_profile,
                    "%s: entry %s profile %s, want %s",
                    full,
                    entry.name,
                    config.profile,
                    want_profile,
                )
                flag_profile := ""
                for flag, flag_index in config.compiler_flags {
                    if flag == "/T" && flag_index + 1 < len(config.compiler_flags) {
                        flag_profile = config.compiler_flags[flag_index + 1]
                    }
                }
                testing.expectf(
                    t,
                    flag_profile == want_profile,
                    "%s: entry %s compiler flags /T %s, want %s",
                    full,
                    entry.name,
                    flag_profile,
                    want_profile,
                )
                if section.kind == .Dxbc {
                    shader_type, major, type_ok := compare_dxbc_program(section.data)
                    want_type, stage_ok := compare_expected_dxbc_type(entry.stage)
                    testing.expectf(
                        t,
                        type_ok && stage_ok && shader_type == want_type && major == 5,
                        "%s: entry %s DXBC type %d major %d, want type %d major 5",
                        full,
                        entry.name,
                        shader_type,
                        major,
                        want_type,
                    )
                    dxbc_count += 1
                    if entry.stage == .Compute {
                        compute_dxbc_count += 1
                    }
                }
            case .Spirv:
                config, config_ok := record.config.(artifact.Spirv_Config)
                testing.expectf(t, config_ok, "%s: SPIR-V payload has no SPIR-V config", full)
                if !config_ok || len(section.data) < 8 {
                    continue
                }
                word, word_ok := compare_package_u32_le(section.data, 4)
                major := u8((word >> 16) & 0xFF)
                minor := u8((word >> 8) & 0xFF)
                testing.expectf(
                    t,
                    word_ok && config.version_major == major && config.version_minor == minor,
                    "%s: SPIR-V metadata %d.%d does not match header %d.%d",
                    full,
                    config.version_major,
                    config.version_minor,
                    major,
                    minor,
                )
                spirv_count += 1
            case .Glsl, .Wgsl, .Metadata:
            }
        }
        artifact.package_destroy(&decoded)
    }

    testing.expectf(t, package_count > 0, "no real .odsp packages found")
    testing.expectf(t, dxbc_count > 0, "no real DXBC payloads found")
    testing.expectf(t, compute_dxbc_count > 0, "no real compute DXBC payloads found")
    testing.expectf(t, spirv_count > 0, "no real SPIR-V payloads found")
    fmt.printfln(
        "PACKAGE-FILES packages=%d dxbc=%d compute_dxbc=%d spirv=%d",
        package_count,
        dxbc_count,
        compute_dxbc_count,
        spirv_count,
    )
}
