#+build !js
package shader
import "core:os"
import "core:strings"
import "core:testing"


@(private = "file")
CORPUS_DIR :: #directory + "/../../tests/testdata/corpus/naga"

// When set, the truncation test cuts every corpus file every
// ODIN_WGSL_TEST_STRIDE bytes. By default it samples a fixed set of cut points
// per file so the normal test run stays fast.
@(private = "file")
TRUNCATION_STRIDE :: #config(ODIN_WGSL_TEST_STRIDE, 0)

@(private = "file")
FULL_TRUNCATION :: #config(ODIN_WGSL_FULL_TRUNCATION, false)

@(test)
test_naga_corpus_parses :: proc(t: ^testing.T) {
    infos, err := os.read_all_directory_by_path(CORPUS_DIR, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read corpus directory %s: %v", CORPUS_DIR, err)
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)

    total := 0
    failed := 0
    for info in infos {
        if info.type != .Regular || !strings.has_suffix(info.name, ".wgsl") {
            continue
        }
        total += 1
        data, read_err := os.read_entire_file(info.fullpath, context.allocator)
        if read_err != nil {
            failed += 1
            testing.expectf(t, false, "failed to read %s", info.fullpath)
            continue
        }
        src := string(data)
        result := wgsl_parse(src)
        if !wgsl_parse_ok(&result) {
            failed += 1
            if failed <= 8 {
                sb := strings.builder_make()
                for dg, i in result.diagnostics {
                    diag_write_diagnostic(&sb, src, info.name, dg)
                    if i >= 6 {
                        break
                    }
                }
                testing.expectf(
                    t,
                    false,
                    "corpus file failed to parse:\n%s",
                    strings.to_string(sb),
                )
                strings.builder_destroy(&sb)
            }
        }
        wgsl_parse_result_destroy(&result)
        delete(data, context.allocator)
    }

    testing.expectf(t, total == 192, "expected 192 corpus files, found %d", total)
    testing.expectf(t, failed == 0, "%d of %d corpus files failed to parse", failed, total)
}

@(test)
test_naga_corpus_truncations_do_not_crash :: proc(t: ^testing.T) {
    infos, err := os.read_all_directory_by_path(CORPUS_DIR, context.allocator)
    if err != nil {
        testing.expectf(t, false, "failed to read corpus directory %s: %v", CORPUS_DIR, err)
        return
    }
    defer os.file_info_slice_delete(infos, context.allocator)

    for info in infos {
        if info.type != .Regular || !strings.has_suffix(info.name, ".wgsl") {
            continue
        }
        data, read_err := os.read_entire_file(info.fullpath, context.allocator)
        if read_err != nil {
            testing.expectf(t, false, "failed to read %s", info.fullpath)
            continue
        }
        src := string(data)
        // Parse prefixes of the source. Every prefix must terminate cleanly and
        // report diagnostics instead of panicking or looping forever.
        if FULL_TRUNCATION {
            stride := TRUNCATION_STRIDE > 0 ? TRUNCATION_STRIDE : 17
            for cut := 0; cut < len(src); cut += stride {
                result := wgsl_parse(src[:cut])
                wgsl_parse_result_destroy(&result)
            }
        } else {
            // Deterministic sample of cut points: near the start, spread across
            // the file, and near lexical boundaries like the last byte.
            sample_points := 12
            last := -1
            for i in 0 ..< sample_points {
                cut := len(src) * i / sample_points
                if cut == last {
                    continue
                }
                last = cut
                result := wgsl_parse(src[:cut])
                wgsl_parse_result_destroy(&result)
            }
            for cut in ([]int{1, 2, 3, len(src) - 1, len(src) - 2}) {
                if cut > 0 && cut < len(src) && cut != last {
                    result := wgsl_parse(src[:cut])
                    wgsl_parse_result_destroy(&result)
                }
            }
        }
        result := wgsl_parse(src)
        wgsl_parse_result_destroy(&result)
        delete(data, context.allocator)
    }
}
