#+build !js
package valid

import "core:os"
import "core:strings"
import "core:testing"

import features "../features"
import lower "../lower"
import wgsl "../wgsl"

@(private = "file")
features_from_unit :: proc(unit: ^wgsl.Translation_Unit) -> Features {
    return features.from_unit(unit)
}


@(private = "file")
collect_wgsl_files :: proc(dir: string, out: ^[dynamic]string) {
    infos, err := os.read_all_directory_by_path(dir, context.allocator)
    if err != nil {
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)
    for info in infos {
        if info.type == .Directory {
            collect_wgsl_files(info.fullpath, out)
        } else if strings.has_suffix(info.name, ".wgsl") {
            append(out, strings.clone(info.fullpath))
        }
    }
}

@(private = "file")
check_example_file :: proc(t: ^testing.T, path: string) -> bool {
    data, err := os.read_entire_file(path, context.allocator)
    if err != nil {
        testing.expectf(t, false, "%s: failed to read", path)
        return false
    }
    defer delete(data, context.allocator)

    src := string(data)
    parsed := wgsl.parse(src)
    defer wgsl.parse_result_destroy(&parsed)
    if !wgsl.parse_ok(&parsed) {
        testing.expectf(t, false, "%s: parse failed: %s", path, parsed.diagnostics[0].message)
        return false
    }
    lowered := lower.lower(parsed.unit, src)
    defer lower.result_destroy(&lowered)
    if len(lowered.diagnostics) > 0 {
        testing.expectf(t, false, "%s: lowering failed: %s", path, lowered.diagnostics[0].message)
        return false
    }
    checked := validate(lowered.module, Options{features = features_from_unit(parsed.unit)})
    defer result_destroy(&checked)
    if len(checked.diagnostics) > 0 {
        dg := checked.diagnostics[0]
        testing.expectf(t, false, "%s: validation failed: [%s] %s", path, dg.code, dg.message)
        return false
    }
    return true
}

@(test)
test_valid_examples :: proc(t: ^testing.T) {
    root := strings.concatenate({#directory, "/../../.."})
    defer delete(root)
    examples_dir := strings.concatenate({root, "/examples"})
    defer delete(examples_dir)

    files: [dynamic]string
    files.allocator = context.allocator
    defer {
        for file in files {
            delete(file)
        }
        delete(files)
    }
    collect_wgsl_files(examples_dir, &files)
    if len(files) == 0 {
        return
    }

    failures := 0
    for path in files {
        if !check_example_file(t, path) {
            failures += 1
            if failures >= 5 {
                break
            }
        }
    }
    testing.expect(t, failures == 0)
}
