#!/usr/bin/env python3
"""Builds and runs the multi-threaded Vulkan surface lifecycle stress test.

Standalone test under tests/surface_stress (no example framework): it creates
its own window, device and surface directly. Worker threads repeatedly
unconfigure and reconfigure the Vulkan surface while the main thread acquires,
renders, submits, and presents frames. The app exits on its own and reports an
explicit PASS line.
"""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def die(message, code=1):
    print(message, file=sys.stderr)
    raise SystemExit(code)


def main():
    parser = argparse.ArgumentParser(description="Build and run the Vulkan surface lifecycle stress test.")
    parser.add_argument("--timeout-seconds", type=int, default=120)
    args = parser.parse_args()

    test_dir = Path(__file__).resolve().parent
    repo_root = test_dir.parent.parent
    build_dir = test_dir.parent / "build"
    target = "surface_stress"
    exe = build_dir / (f"{target}.exe" if os.name == "nt" else target)
    stdout_path = build_dir / f"{target}.stdout.txt"
    stderr_path = build_dir / f"{target}.stderr.txt"

    build_dir.mkdir(parents=True, exist_ok=True)

    print("=== Build Vulkan surface stress target")
    try:
        build = subprocess.run(
            ["odin", "build", "tests/surface_stress", "-debug", f"-out:{exe}"],
            cwd=str(repo_root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        die(f"Failed to build {target} (exit 1): {exc}")
    if build.stdout:
        print(build.stdout, end="" if build.stdout.endswith("\n") else "\n")
    build_code = build.returncode
    if build_code != 0 or not exe.exists():
        die(f"Failed to build {target} (exit {build_code})")

    for path in (stdout_path, stderr_path):
        try:
            path.unlink()
        except FileNotFoundError:
            pass

    print(f"=== Run {target} (timeout {args.timeout_seconds}s)")
    with open(stdout_path, "wb") as out_file, open(stderr_path, "wb") as err_file:
        proc = subprocess.Popen(
            [str(exe)],
            cwd=str(repo_root),
            stdout=out_file,
            stderr=err_file,
        )
        try:
            proc.wait(timeout=args.timeout_seconds)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait()
            die(f"{target} timed out; logs: {stdout_path}, {stderr_path}")
    exit_code = proc.returncode

    output_lines = []
    for path in (stdout_path, stderr_path):
        if path.exists():
            output_lines.extend(path.read_text(errors="replace").splitlines())
    for line in output_lines:
        print(line)

    if exit_code is not None and exit_code != 0:
        die(f"{target} exited with code {exit_code}; logs: {stdout_path}, {stderr_path}")
    joined = "\n".join(output_lines)
    if not re.search(
        r"SURFACE_STRESS PASS frames=\d+ reconfigures=\d+ no_draws=\d+ "
        r"abandoned_encoders=\d+ abandoned_command_buffers=\d+",
        joined,
        re.IGNORECASE,
    ):
        die(f"{target} exited without its PASS marker; logs: {stdout_path}, {stderr_path}")
    if re.search(r"VUID-|SYNC-|runtime assertion|panic:", joined, re.IGNORECASE):
        die(f"{target} emitted a Vulkan validation/runtime error; logs: {stdout_path}, {stderr_path}")

    print("SURFACE STRESS PASSED")
    return 0


if __name__ == "__main__":
    sys.exit(main())
