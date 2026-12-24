#!/usr/bin/env python3
"""Headless Vulkan backend benchmark runner with optional paired interleaved A/B comparison.

Builds `tests/bench` in release mode (`-o:speed -no-bounds-check`) and runs
either a full suite of Vulkan backend benchmarks or a specific benchmark
workload (`draw_overhead`, `dynamic_uniforms`, `multipass`, `compute`,
`parallel_encode`, `state`, `churn`, `memory`), reporting median-of-medians,
spread, and paired A/B speedup when `--baseline-exe` is supplied. The `memory`
workload also prints `MEASURE-GPU-MEM` phase lines with allocator block,
allocation and fragmentation counters.
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

DEFAULT_SUITES = [
    "bundle", "bundle_shared", "manual", "manual_shared", "write_buffer",
    "dyn_offset", "multipass", "compute", "parallel",
]

MEASURE_LINE = re.compile(r"MEASURE-GPU (\S+) (\d+) ([0-9.,]+) ([0-9.,]+) (\d+)")
QUARTERS_LINE = re.compile(r"MEASURE-GPU-QUARTERS[^\r\n]*?(\S+)\s*$", re.MULTILINE)
MEM_LINE = re.compile(r"^MEASURE-GPU-MEM [^\r\n]*", re.MULTILINE)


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


def build_workloads(count, frames, passes, threads, churn_count, memory_count):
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
        "churn_buffer": {
            "args": [
                "--bench", "churn", "--op", "buffer",
                "--count", str(churn_count), "--frames", str(frames),
            ],
            "label": f"churn [buffer, n={churn_count}]",
        },
        "churn_texture": {
            "args": [
                "--bench", "churn", "--op", "texture",
                "--count", str(churn_count), "--frames", str(frames),
            ],
            "label": f"churn [texture, n={churn_count}]",
        },
        "churn_mixed": {
            "args": [
                "--bench", "churn", "--op", "mixed",
                "--count", str(churn_count), "--frames", str(frames),
            ],
            "label": f"churn [mixed, n={churn_count}]",
        },
        "memory": {
            "args": ["--bench", "memory", "--count", str(memory_count)],
            "label": f"memory [n={memory_count}]",
        },
    }


def invoke_bench_once(binary, run_args, repo_root):
    try:
        proc = subprocess.run(
            [str(binary), *run_args],
            cwd=str(repo_root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        die(f"failed to run {binary}: {exc}")
    output = proc.stdout
    if proc.returncode != 0:
        die(f"vk_bench failed ({binary}):\n{output}")
    match = MEASURE_LINE.search(output)
    if not match:
        die(f"missing MEASURE-GPU line:\n{output}")
    median = float(match.group(3).replace(",", "."))
    p95 = float(match.group(4).replace(",", "."))
    quarters = QUARTERS_LINE.search(output)
    settled = bool(quarters and quarters.group(1) == "settled")
    return {
        "median": median,
        "p95": p95,
        "settled": settled,
        "mem": MEM_LINE.findall(output),
    }


def stats_summary(run_list):
    medians = sorted(run["median"] for run in run_list)
    mid = medians[len(medians) // 2]
    low = medians[0]
    high = medians[-1]
    spread = (high - low) / low * 100.0 if low > 0 else 0.0
    return {"median": mid, "min": low, "max": high, "spread": spread}


def main():
    parser = argparse.ArgumentParser(description="Headless Vulkan backend benchmark runner with optional paired A/B comparison.")
    parser.add_argument("--suite", action="append", metavar="NAMES",
                        help="Comma-separated suite names or repeated flag; defaults to all suites.")
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--frames", type=int, default=400)
    parser.add_argument("--count", type=int, default=5000)
    parser.add_argument("--passes", type=int, default=8)
    parser.add_argument("--threads", type=int, default=4)
    parser.add_argument("--churn-count", type=int, default=64)
    parser.add_argument("--memory-count", type=int, default=32)
    parser.add_argument("--baseline-exe", default="")
    parser.add_argument("--candidate-exe", default="")
    parser.add_argument("--define", action="append", default=[], metavar="NAME=VALUE",
                        help="Pass -define:NAME=VALUE to the candidate build; repeatable.")
    parser.add_argument("--disable-assert", action="store_true",
                        help="Add -disable-assert to the release build flags.")
    parser.add_argument("--save-baseline", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()

    suites = parse_suites(args.suite)

    repo_root = Path(__file__).resolve().parents[2]
    out_dir = repo_root / "tests" / "build"
    out_dir.mkdir(parents=True, exist_ok=True)

    default_exe = out_dir / ("vk_bench.exe" if os.name == "nt" else "vk_bench")
    exe = Path(args.candidate_exe) if args.candidate_exe else default_exe
    if not exe.is_absolute():
        exe = repo_root / exe
    baseline_default = out_dir / ("vk_bench_baseline.exe" if os.name == "nt" else "vk_bench_baseline")

    if not args.skip_build:
        print("=== Build vk_bench (release) ===")
        flags = [
            "build", str(repo_root / "tests" / "bench"), f"-out:{exe}",
            "-o:speed", "-no-bounds-check",
        ]
        if args.disable_assert:
            flags.append("-disable-assert")
        for define in args.define:
            flags.append(f"-define:{define}")
        try:
            build = subprocess.run(
                ["odin", *flags],
                cwd=str(repo_root),
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                errors="replace",
            )
        except OSError as exc:
            die(f"build failed: {exc}")
        if build.returncode != 0:
            die(f"build failed:\n{build.stdout}")
        print(f"  ok  {exe}")
        if args.save_baseline:
            shutil.copyfile(exe, baseline_default)
            print(f"  saved baseline -> {baseline_default}")
        print("")

    if not exe.exists():
        die(f"missing candidate executable: {exe}")

    workloads = build_workloads(
        args.count,
        args.frames,
        args.passes,
        args.threads,
        args.churn_count,
        args.memory_count,
    )

    baseline_path = None
    if args.baseline_exe:
        candidate = Path(args.baseline_exe)
        if not candidate.is_absolute():
            candidate = repo_root / candidate
        if candidate.exists():
            baseline_path = candidate
    has_baseline = baseline_path is not None

    for key in suites:
        workload = workloads.get(key)
        if workload is None:
            die(f"unknown suite item '{key}'")

        print(f"=== {workload['label']} ({args.runs} runs) ===")
        cur_samples = []
        base_samples = []

        for run in range(1, args.runs + 1):
            if has_baseline:
                if run % 2 == 1:
                    base_res = invoke_bench_once(baseline_path, workload["args"], repo_root)
                    cur_res = invoke_bench_once(exe, workload["args"], repo_root)
                else:
                    cur_res = invoke_bench_once(exe, workload["args"], repo_root)
                    base_res = invoke_bench_once(baseline_path, workload["args"], repo_root)
                base_samples.append(base_res)
                cur_samples.append(cur_res)
                delta = (cur_res["median"] - base_res["median"]) / base_res["median"] * 100.0
                print(
                    f"  run {run}/{args.runs}  base={base_res['median']:>8.1f} us  "
                    f"curr={cur_res['median']:>8.1f} us  delta={delta:>6.2f}%"
                )
            else:
                cur_res = invoke_bench_once(exe, workload["args"], repo_root)
                cur_samples.append(cur_res)
                settled = "settled" if cur_res["settled"] else "NOT-SETTLED"
                print(
                    f"  run {run}/{args.runs}  median={cur_res['median']:>8.1f} us  "
                    f"p95={cur_res['p95']:>8.1f} us  {settled}"
                )

        cur_sum = stats_summary(cur_samples)
        if has_baseline:
            base_sum = stats_summary(base_samples)
            pct = (cur_sum["median"] - base_sum["median"]) / base_sum["median"] * 100.0
            print(
                f"  SUMMARY: base={base_sum['median']:>8.1f} us (spread {base_sum['spread']:.1f}%) -> "
                f"curr={cur_sum['median']:>8.1f} us (spread {cur_sum['spread']:.1f}%)  [{pct:>6.2f}%]"
            )
            for line in base_samples[0]["mem"]:
                print(f"  base {line}")
            for line in cur_samples[0]["mem"]:
                print(f"  curr {line}")
        else:
            print(
                f"  SUMMARY: median={cur_sum['median']:>8.1f} us  min={cur_sum['min']:>8.1f}  "
                f"max={cur_sum['max']:>8.1f}  spread={cur_sum['spread']:.1f}%"
            )
            for line in cur_samples[0]["mem"]:
                print(f"  curr {line}")
        print("")

    return 0


if __name__ == "__main__":
    sys.exit(main())
