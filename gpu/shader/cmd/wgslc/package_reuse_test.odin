package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

import artifact "../../artifact"

@(private = "file")
reuse_test_source_42 :: `@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(1)
fn main() {
    data[0] = 42u;
}
`

@(private = "file")
reuse_test_source_43 :: `@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(1)
fn main() {
    data[0] = 43u;
}
`

@(private = "file")
reuse_test_source_renamed :: `@group(0) @binding(0) var<storage, read_write> data: array<u32>;
@compute @workgroup_size(1)
fn renamed() {
    data[0] = 42u;
}
`

@(private = "file")
write_shader_source :: proc(t: ^testing.T, path, source: string) -> bool {
    err := os.write_entire_file(path, transmute([]u8)source)
    testing.expect_value(t, err, nil)
    return err == nil
}

@(private = "file")
build_fake_dxbc_baseline :: proc(
    t: ^testing.T,
    shader_path: string,
) -> (
    out: []u8,
    ok: bool,
) {
    // Build the metadata/source hash with the HLSL backend, which does not
    // require FXC, then attach a fake DXBC payload to exercise reuse validation.
    hlsl_pkg, herr := build_package_bytes(
        shader_path,
        Package_Options{hlsl = true, no_wgsl = true},
        context.allocator,
    )
    if len(herr) > 0 {
        testing.expectf(t, false, "baseline HLSL package failed: %s", herr)
        delete(herr, context.allocator)
        return nil, false
    }
    defer delete(hlsl_pkg, context.allocator)

    decoded: artifact.Decoded_Package
    derr := artifact.decode_package(hlsl_pkg, context.allocator, &decoded)
    if len(derr) > 0 {
        testing.expectf(t, false, "baseline package decode failed: %s", derr)
        return nil, false
    }
    defer artifact.package_destroy(&decoded)

    fake_dxbc := [4]u8{'D', 'X', 'B', 'C'}
    records := make([dynamic]artifact.Payload_Metadata, context.temp_allocator)
    sections := make([dynamic]artifact.Payload_Section, context.temp_allocator)
    for record in decoded.metadata.payloads {
        if record.backend != .D3D11 {
            continue
        }
        section_index := int(record.section_index)
        if section_index <= 0 || section_index >= len(decoded.sections) {
            continue
        }
        if decoded.sections[section_index].kind != .Hlsl {
            continue
        }
        config, config_ok := record.config.(artifact.D3D_Compiler_Config)
        if !config_ok || len(config.source_hash) == 0 {
            testing.expect(t, false, "HLSL baseline is missing a source hash")
            return nil, false
        }
        append(
            &records,
            artifact.Payload_Metadata {
                section_index = u32(len(sections) + 1),
                backend       = .D3D11,
                entry_index   = record.entry_index,
                stage         = record.stage,
                config        = record.config,
            },
        )
        append(
            &sections,
            artifact.Payload_Section {
                kind = .Dxbc,
                data = fake_dxbc[:],
            },
        )
    }
    if len(records) == 0 {
        testing.expect(t, false, "baseline package produced no HLSL payload")
        return nil, false
    }

    meta := decoded.metadata
    meta.payloads = records[:]
    encoded, encode_err := artifact.encode_package(meta, sections[:], context.allocator)
    if len(encode_err) > 0 {
        testing.expectf(t, false, "baseline encode failed: %s", encode_err)
        return nil, false
    }
    return encoded, true
}

@(test)
test_package_reuse_rejects_edited_shader_without_fxc :: proc(t: ^testing.T) {
    temp_dir, dir_err := os.make_directory_temp("", "wgslc-reuse-*", context.allocator)
    if dir_err != nil {
        testing.expectf(t, false, "failed to create temporary directory: %v", dir_err)
        return
    }
    defer os.remove_all(temp_dir)
    defer delete(temp_dir, context.allocator)

    shader_path := fmt.aprintf("%s/shader.wgsl", temp_dir, allocator = context.allocator)
    defer delete(shader_path, context.allocator)
    baseline_path := fmt.aprintf("%s/baseline.odsp", temp_dir, allocator = context.allocator)
    defer delete(baseline_path, context.allocator)

    if !write_shader_source(t, shader_path, reuse_test_source_42) {
        return
    }
    baseline, baseline_ok := build_fake_dxbc_baseline(t, shader_path)
    if !baseline_ok {
        return
    }
    defer delete(baseline, context.allocator)
    if err := os.write_entire_file(baseline_path, baseline); err != nil {
        testing.expectf(t, false, "failed to write baseline package: %v", err)
        return
    }

    // Rebuilding without FXC with unchanged source succeeds and preserves DXBC.
    reuse_options := Package_Options {
        spirv           = true,
        no_wgsl         = true,
        reuse_dxbc_path = baseline_path,
    }
    rebuilt, rebuilt_err := build_package_bytes(shader_path, reuse_options, context.allocator)
    if len(rebuilt_err) > 0 {
        testing.expectf(t, false, "unchanged shader reuse failed: %s", rebuilt_err)
        delete(rebuilt_err, context.allocator)
        return
    }
    defer delete(rebuilt, context.allocator)

    // Editing the shader must invalidate the stored DXBC source hash.
    if !write_shader_source(t, shader_path, reuse_test_source_43) {
        return
    }
    changed, changed_err := build_package_bytes(shader_path, reuse_options, context.allocator)
    if changed != nil {
        delete(changed, context.allocator)
    }
    testing.expect(t, len(changed_err) > 0, "edited shader unexpectedly reused DXBC")
    if len(changed_err) > 0 {
        testing.expect(t, strings.contains(changed_err, "does not match"))
        delete(changed_err, context.allocator)
    }

    // Renaming/removing an entry point must also fail reuse.
    if !write_shader_source(t, shader_path, reuse_test_source_renamed) {
        return
    }
    renamed, renamed_err := build_package_bytes(shader_path, reuse_options, context.allocator)
    if renamed != nil {
        delete(renamed, context.allocator)
    }
    testing.expect(t, len(renamed_err) > 0, "renamed entry point unexpectedly reused DXBC")
    if len(renamed_err) > 0 {
        testing.expect(t, strings.contains(renamed_err, "entry point"))
        delete(renamed_err, context.allocator)
    }
}

@(test)
test_wgslc_package_rejects_dependent_override :: proc(t: ^testing.T) {
    dir, err := os.make_directory_temp("", "wgslc-dependent-*", context.allocator)
    testing.expect_value(t, err, nil)
    if err != nil {
        return
    }
    defer os.remove_all(dir)
    defer delete(dir, context.allocator)
    path := fmt.aprintf("%s/dependent.wgsl", dir, allocator = context.allocator)
    defer delete(path)
    src := `
override a: u32 = 1u;
override b: u32 = a * 2u;

@compute @workgroup_size(1)
fn main() {
    _ = b;
}
`
    if !write_shader_source(t, path, src) {
        return
    }
    data, build_err := build_package_bytes(
        path,
        Package_Options{no_wgsl = true},
        context.allocator,
    )
    testing.expect(t, data == nil, "dependent override package was built")
    testing.expect(t, strings.contains(build_err, "depends on another override"))
    if len(build_err) > 0 {
        delete(build_err, context.allocator)
    }
}
