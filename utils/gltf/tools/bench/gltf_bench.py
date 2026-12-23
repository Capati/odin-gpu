#!/usr/bin/env python3
"""Builds and runs the glTF initial-load benchmark: vendor:cgltf vs utils/gltf.

Compiles utils/gltf/tools/bench in release (`odin -o:size -disable-assert
-no-bounds-check`), then runs it against a model file. The benchmark loads the
model with both parsers N times (one warmup load per parser is discarded) and
reports min/median/mean/max per phase: parse, load_buffers, and the two combined.

Options:
    --model PATH       Path to the .glb/.gltf to load. Defaults to the
                       DamagedHelmet model used by gltf_compare.
    --iterations N     Timed iterations per parser (default 30).
    --skip-build       Reuse an existing tests/build/gltf_bench binary.

Examples:
    utils/gltf/tools/bench/gltf_bench.py
    utils/gltf/tools/bench/gltf_bench.py --model examples/build/assets/models/Sponza.glb --iterations 100
"""

import argparse
import os
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def main():
    parser = argparse.ArgumentParser(description="Build and run the glTF initial-load benchmark.")
    parser.add_argument("--model", default="examples/build/assets/models/DamagedHelmet.glb")
    parser.add_argument("--iterations", type=int, default=30)
    parser.add_argument("--skip-build", action="store_true")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[4]
    out_dir = repo_root / "tests" / "build"
    exe = out_dir / ("gltf_bench.exe" if os.name == "nt" else "gltf_bench")

    if not args.skip_build:
        print("=== Build (release)")
        out_dir.mkdir(parents=True, exist_ok=True)
        try:
            build = subprocess.run(
                [
                    "odin", "build", "utils/gltf/tools/bench",
                    "-o:size", "-disable-assert", "-no-bounds-check",
                    f"-out:{exe}",
                ],
                cwd=str(repo_root),
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                errors="replace",
            )
        except OSError as exc:
            print(exc)
            print("build failed (exit 1)")
            return 1
        code = build.returncode
        if code != 0:
            if build.stdout:
                print(build.stdout, end="" if build.stdout.endswith("\n") else "\n")
            print(f"build failed (exit {code})")
            return code
        print(f"  ok    {exe}")
    elif not exe.exists():
        print(f"--skip-build set but {exe} does not exist")
        return 1

    print("")
    print("=== Benchmark")
    try:
        bench = subprocess.run([str(exe), args.model, str(args.iterations)], cwd=str(repo_root))
        code = bench.returncode
    except OSError as exc:
        print(exc)
        print("benchmark failed (exit 1)")
        return 1

    if code != 0:
        print(f"benchmark failed (exit {code})")
    return code


if __name__ == "__main__":
    sys.exit(main())
