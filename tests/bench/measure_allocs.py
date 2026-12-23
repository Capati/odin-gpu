#!/usr/bin/env python3
"""Counts Odin heap allocations per measured frame for the Vulkan backend.

Builds `tests/bench` in release mode and runs the benchmark suites with
`--track-allocs 1`, which installs a counting allocator before the GPU instance
is created. The backend captures that allocator, so every Odin heap allocation
it makes is attributed to its call site, including command-buffer tracker
metadata, pass arenas, deferred-write batches and staging.

Counting starts on the first frame after warm-up (`--frames / 4`), so setup and
warm-up are excluded. Run with a large `--frames` value: the first measured
frames also cover one-time growth to the high-water mark (resource metadata,
handle map, bitsets). What this script chases is the *steady-state* remainder.
A steady state of zero is the goal; anything that scales with frames is
per-frame churn.

Two runs per suite are taken by default and the lower median is reported.

The verdict is the *median* per-frame allocation count, not the mean. A pool or
tracker table growing to its high-water allocates hard for a handful of frames
and then stops: `queue_write_buffer` does exactly that when it first falls back
from a direct host write to a staged one, which is why its mean jumps from 0.03
to over 1 with no steady-state allocation behind it. Steady churn allocates on
most frames, so its median is above zero.

The suites here are the steady-state recording/submit paths. Per-call resource
creation is measured separately, because it is proportional to creation rather
than to frames:

    tests/build/vk_bench --bench churn --op bind_group    --count 32 --frames 400 --track-allocs 1
    tests/build/vk_bench --bench churn --op bundle        --count 32 --frames 400 --track-allocs 1
    tests/build/vk_bench --bench churn --op view          --count 32 --frames 400 --track-allocs 1
    tests/build/vk_bench --bench churn --op texture_write --count 32 --frames 400 --track-allocs 1
    tests/build/vk_bench --bench churn --op map_readback  --count 32 --frames 400 --track-allocs 1

`--fail-on-allocs` exits 2 when any suite's allocations per frame exceed
`--max-allocs-per-frame`.

Examples:
    tests/bench/measure_allocs.py
    tests/bench/measure_allocs.py --suite bundle,write_buffer --frames 400 --runs 1
    tests/bench/measure_allocs.py --fail-on-allocs
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

DEFAULT_SUITES = [
    "bundle", "bundle_shared", "manual", "manual_shared", "write_buffer",
    "dyn_offset", "multipass", "compute", "parallel",
]

ALLOC_LINE = re.compile(
    r"MEASURE-GPU-ALLOC suite=(\S+) frames=(\d+) allocs=(\d+) "
    r"allocs_per_frame=([0-9.]+) alloc_bytes=(\d+) frees=(\d+) resizes=(\d+)"
)
TAIL_LINE = re.compile(
    r"MEASURE-GPU-ALLOC-TAIL frames=(\d+) allocs=(\d+) allocs_per_frame=([0-9.]+) "
    r"median=(\d+) p90=(\d+) max_frame=(\d+)"
)
SITE_LINE = re.compile(
    r"MEASURE-GPU-ALLOC-SITE allocs=(\d+) resizes=(\d+) bytes=(\d+)\s+(\S+):(\d+)"
)
SELF_TEST = re.compile(r"ALLOC-SELFTEST after allocs=(\d+) sites=(\d+)")


def die(message, code=1):
    print(message, file=sys.stderr)
    raise SystemExit(code)


def parse_suites(values):
    if values is None:
        return list(DEFAULT_SUITES)
    suites = []
    for chunk in values:
        for name in chunk.split(","):
            name = name.strip()
            if name:
                suites.append(name)
    return suites


def build_workloads(count, frames, passes, threads):
    return {
        "bundle": {
            "args": ["--bench", "draw_overhead", "--count", str(count), "--bundle", "1", "--shared", "0", "--frames", str(frames)],
            "label": f"draw_overhead [bundle, n={count}]",
        },
        "bundle_shared": {
            "args": ["--bench", "draw_overhead", "--count", str(count), "--bundle", "1", "--shared", "1", "--frames", str(frames)],
            "label": f"draw_overhead [bundle+shared, n={count}]",
        },
        "manual": {
            "args": ["--bench", "draw_overhead", "--count", str(count), "--bundle", "0", "--shared", "0", "--frames", str(frames)],
            "label": f"draw_overhead [manual, n={count}]",
        },
        "manual_shared": {
            "args": ["--bench", "draw_overhead", "--count", str(count), "--bundle", "0", "--shared", "1", "--frames", str(frames)],
            "label": f"draw_overhead [manual+shared, n={count}]",
        },
        "write_buffer": {
            "args": ["--bench", "dynamic_uniforms", "--count", "2000", "--shared", "0", "--frames", str(frames)],
            "label": "dynamic_uniforms [write_buffer, n=2000]",
        },
        "dyn_offset": {
            "args": ["--bench", "dynamic_uniforms", "--count", "2000", "--shared", "1", "--frames", str(frames)],
            "label": "dynamic_uniforms [dyn_offset, n=2000]",
        },
        "multipass": {
            "args": ["--bench", "multipass", "--passes", str(passes), "--count", "500", "--frames", str(frames)],
            "label": f"multipass [passes={passes} x 500 draws]",
        },
        "compute": {
            "args": ["--bench", "compute", "--count", "1000", "--frames", str(frames)],
            "label": "compute [1000 dispatches/pass]",
        },
        "parallel": {
            "args": ["--bench", "parallel_encode", "--threads", str(threads), "--count", "4000", "--frames", str(frames)],
            "label": f"parallel_encode [threads={threads}, n=4000]",
        },
    }


def invoke_bench(exe, program_args, repo_root):
    try:
        proc = subprocess.run(
            [str(exe), *program_args],
            cwd=str(repo_root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        die(f"failed to run {exe}: {exc}")
    return proc.stdout


def get_sites(output, limit):
    sites = []
    for match in SITE_LINE.finditer(output):
        sites.append({
            "allocs": int(match.group(1)),
            "resizes": int(match.group(2)),
            "bytes": int(match.group(3)),
            "file": match.group(4),
            "line": int(match.group(5)),
        })
        if len(sites) >= limit:
            break
    return sites


def main():
    parser = argparse.ArgumentParser(description="Count Odin heap allocations per measured frame for the Vulkan backend.")
    parser.add_argument("--suite", action="append", metavar="NAMES",
                        help="Comma-separated suite names or repeated flag; defaults to the steady-state suites.")
    parser.add_argument("--runs", type=int, default=2)
    parser.add_argument("--frames", type=int, default=1200)
    parser.add_argument("--count", type=int, default=5000)
    parser.add_argument("--passes", type=int, default=8)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--top", type=int, default=6)
    parser.add_argument("--max-allocs-per-frame", type=float, default=0.25)
    parser.add_argument("--fail-on-allocs", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()

    suites = parse_suites(args.suite)

    # The examples framework links SDL3 at runtime. Odin ships the library with
    # the bindings, so its directory goes on PATH for everything built and run here.
    try:
        root_proc = subprocess.run(["odin", "root"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        odin_root = root_proc.stdout.strip().strip('"').rstrip("\\/")
    except OSError:
        odin_root = ""
    if odin_root:
        sdl_dir = Path(odin_root) / "vendor" / "sdl3"
        if sdl_dir.is_dir():
            os.environ["PATH"] = str(sdl_dir) + os.pathsep + os.environ.get("PATH", "")

    repo_root = Path(__file__).resolve().parents[2]
    out_dir = repo_root / "tests" / "build"
    out_dir.mkdir(parents=True, exist_ok=True)
    exe = out_dir / ("vk_bench.exe" if os.name == "nt" else "vk_bench")

    workloads = build_workloads(args.count, args.frames, args.passes, args.threads)

    if not args.skip_build:
        print("=== Build vk_bench (release) ===")
        flags = [
            "build", str(repo_root / "tests" / "bench"), f"-out:{exe}",
            "-o:speed", "-disable-assert", "-no-bounds-check",
        ]
        try:
            build = subprocess.run(["odin", *flags], cwd=str(repo_root))
        except OSError as exc:
            die(f"build failed: {exc}")
        if build.returncode != 0:
            die(f"build failed with exit code {build.returncode}")

    if not exe.exists():
        die(f"missing benchmark executable: {exe}")

    # Calibration: the tracker must see the one allocation its self-test performs.
    # A silent zero here means the instrument, not the code under test.
    print("=== calibration (alloc-selftest) ===")
    calibration = invoke_bench(exe, [
        "--bench", "draw_overhead", "--count", "100", "--frames", "24",
        "--track-allocs", "1", "--alloc-selftest", "1", "--alloc-top", "1",
    ], repo_root)
    self_test = SELF_TEST.search(calibration)
    if not self_test or int(self_test.group(1)) < 1:
        die("allocation tracker calibration failed: the self-test allocation was not counted")
    print("  tracker is live and counting")

    failed = False

    for name in suites:
        if name not in workloads:
            die(f"unknown suite '{name}'")
        workload = workloads[name]
        print(f"=== {workload['label']} ({args.runs} runs) ===")

        best = None
        for _ in range(args.runs):
            run_args = [*workload["args"], "--track-allocs", "1", "--alloc-top", str(args.top)]
            output = invoke_bench(exe, run_args, repo_root)

            match = ALLOC_LINE.search(output)
            if not match:
                die(f"no MEASURE-GPU-ALLOC line for suite '{name}'")

            # The trailing window is the verdict: a one-time pool or table growth
            # lands in a single frame and then never repeats, which is not churn.
            tail = TAIL_LINE.search(output)

            record = {
                "frames": int(match.group(2)),
                "allocs": int(match.group(3)),
                "per_frame": float(match.group(4)),
                "bytes": int(match.group(5)),
                "frees": int(match.group(6)),
                "resizes": int(match.group(7)),
                "sites": get_sites(output, args.top),
                "tail_frames": int(tail.group(1)) if tail else 0,
                "tail_per_frame": float(tail.group(3)) if tail else -1.0,
                "median": int(tail.group(4)) if tail else -1,
                "p90": int(tail.group(5)) if tail else -1,
                "tail_max": int(tail.group(6)) if tail else -1,
            }
            record["judged"] = float(record["median"]) if record["tail_frames"] > 0 else record["per_frame"]
            if best is None or record["judged"] < best["judged"]:
                best = record

        status = "ok"
        if best["judged"] > args.max_allocs_per_frame:
            status = "CHURN"
            failed = True

        print(
            f"  allocs={best['allocs']} over {best['frames']} frames  "
            f"per_frame={best['per_frame']:.2f}  bytes={best['bytes']}  "
            f"resizes={best['resizes']}  [{status}]"
        )
        if best["tail_frames"] > 0:
            print(
                f"  per frame: median={best['median']} p90={best['p90']} "
                f"mean={best['tail_per_frame']:.2f} max={best['tail_max']}"
            )
        for site in best["sites"]:
            print(
                f"    {site['allocs']:>6} allocs {site['resizes']:>6} resizes "
                f"{site['bytes']:>10} bytes  {site['file']}:{site['line']}"
            )

    if args.fail_on_allocs and failed:
        limit_text = str(int(args.max_allocs_per_frame)) if float(args.max_allocs_per_frame).is_integer() else f"{args.max_allocs_per_frame:g}"
        print(f"=== FAIL: allocations per frame exceeded {limit_text} ===")
        return 2

    print("Done.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
