#!/usr/bin/env python3
"""Runs every example with shader packages off and on and compares readbacks.

Each example is built in debug mode (validation layers enabled) twice:
without and with `-define:ODIN_SHADER_PACKAGE=true`. Both runs use the
framework's deterministic capture mode (fixed hidden window size, frame count,
time step, seed, and no input) and write the final presented frame's tightly
packed 4-byte texels to a raw file. The two captures must be byte-for-byte
identical.

Usage:
    python examples/capture_compare.py [example ...]

With no arguments all example directories are tested. `info` has no rendered
frame and is reported as not run.
"""

from __future__ import annotations

import hashlib
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

WIDTH = 640
HEIGHT = 360
FRAMES = 8
BUILD_WORKERS = max(1, min(4, os.cpu_count() or 1))
RUN_TIMEOUT_SECONDS = 90

VALIDATION_MARKERS = (
    "GPU validation error",
    "GPU internal error",
    "GPU out-of-memory error",
    "Validation Error",
    "VUID-",
    "allocations not freed",
    "panic:",
    "[ERROR]",
)
NOT_RENDERABLE = {
    "info": "no rendered frame (prints adapter info only)",
}


def example_targets(examples_dir: Path) -> list[str]:
    targets = []
    for path in examples_dir.iterdir():
        if not path.is_dir():
            continue
        if path.name in {"build", "framework", "tools", "__pycache__"}:
            continue
        if any(path.glob("*.odin")):
            targets.append(path.name)
    return sorted(targets)


def build_example(repo_root: Path, out_dir: Path, target: str, package: bool) -> tuple[bool, str]:
    suffix = ".exe" if os.name == "nt" else ""
    mode = "package" if package else "wgsl"
    exe = out_dir / f"{target}_{mode}{suffix}"
    command = [
        "odin",
        "build",
        str(repo_root / "examples" / target),
        f"-out:{exe}",
        "-debug",
        f"-define:ODIN_SHADER_PACKAGE={'true' if package else 'false'}",
    ]
    result = subprocess.run(
        command,
        cwd=repo_root,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        errors="replace",
    )
    if result.returncode != 0:
        return False, (result.stdout or "").strip()
    return True, str(exe)


def capture_example(
    repo_root: Path,
    exe: str,
    out_dir: Path,
    target: str,
    mode: str,
) -> tuple[bool, str, bytes | None]:
    raw_path = out_dir / f"{target}_{mode}.raw"
    try:
        raw_path.unlink()
    except FileNotFoundError:
        pass

    env = os.environ.copy()
    env.update(
        {
            "ODIN_CAPTURE_PATH": str(raw_path),
            "ODIN_CAPTURE_WIDTH": str(WIDTH),
            "ODIN_CAPTURE_HEIGHT": str(HEIGHT),
            "ODIN_CAPTURE_FRAMES": str(FRAMES),
        }
    )

    try:
        result = subprocess.run(
            [exe],
            cwd=repo_root / "examples" / "build",
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
            timeout=RUN_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired:
        return False, f"{mode} run timed out after {RUN_TIMEOUT_SECONDS}s", None
    except OSError as exc:
        return False, f"{mode} run failed to launch: {exc}", None

    combined = (result.stdout or "") + (result.stderr or "")
    problems = []
    if result.returncode != 0:
        problems.append(f"exit code {result.returncode}")
    for marker in VALIDATION_MARKERS:
        if marker in combined:
            problems.append(f"log contains {marker!r}")
    if "CAPTURE saved " not in combined:
        problems.append("capture completion marker missing")

    data = None
    expected_size = WIDTH * HEIGHT * 4
    if raw_path.is_file():
        data = raw_path.read_bytes()
        if len(data) != expected_size:
            problems.append(f"capture size {len(data)} != expected {expected_size}")
    else:
        problems.append("capture file missing")

    if problems:
        first_error = ""
        for line in combined.splitlines():
            if any(marker in line for marker in VALIDATION_MARKERS) or "CAPTURE" in line:
                first_error = line.strip()
                break
        detail = "; ".join(problems)
        if first_error:
            detail += f" [{first_error}]"
        return False, detail, data
    return True, "", data


def compare_captures(a: bytes, b: bytes) -> tuple[bool, str]:
    if len(a) != len(b):
        return False, f"size mismatch {len(a)} vs {len(b)}"
    if a == b:
        digest = hashlib.sha256(a).hexdigest()[:16]
        return True, f"exact match {digest} ({len(a)} bytes)"
    differing = sum(1 for x, y in zip(a, b) if x != y)
    max_delta = max(abs(x - y) for x, y in zip(a, b) if x != y)
    return False, f"{differing} differing bytes, max channel delta {max_delta}"


def test_target(
    repo_root: Path,
    out_dir: Path,
    target: str,
    built: dict[tuple[str, str], tuple[bool, str]],
) -> tuple[str, str, str]:
    for mode in ("wgsl", "package"):
        ok, detail = built[(target, mode)]
        if not ok:
            return "NOT RUN", f"{mode} build failed: {detail.splitlines()[-1] if detail else 'unknown error'}", ""

    captures: dict[str, bytes] = {}
    for mode in ("wgsl", "package"):
        exe = built[(target, mode)][1]
        ok, detail, data = capture_example(repo_root, exe, out_dir, target, mode)
        if not ok or data is None:
            return "FAIL", f"{mode} run: {detail}", ""
        captures[mode] = data

    passed, detail = compare_captures(captures["wgsl"], captures["package"])
    if passed:
        return "PASS", detail, ""
    return "FAIL", detail, ""


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    examples_dir = repo_root / "examples"
    out_dir = examples_dir / "build" / "capture_compare"
    out_dir.mkdir(parents=True, exist_ok=True)

    requested = sys.argv[1:]
    if requested:
        targets = sorted(set(requested))
        missing = [name for name in targets if name not in example_targets(examples_dir)]
        if missing:
            print(f"unknown example(s): {', '.join(missing)}", file=sys.stderr)
            return 2
    else:
        targets = example_targets(examples_dir)

    print(
        f"[CAPTURE] {WIDTH}x{HEIGHT}, {FRAMES} frames, dt=1/60, seed=1, "
        f"validation layers on (debug)"
    )

    build_jobs = []
    for target in targets:
        if target in NOT_RENDERABLE:
            continue
        for mode, package in (("wgsl", False), ("package", True)):
            build_jobs.append((target, mode, package))

    built: dict[tuple[str, str], tuple[bool, str]] = {}
    with ThreadPoolExecutor(max_workers=BUILD_WORKERS) as pool:
        futures = {
            pool.submit(build_example, repo_root, out_dir, target, package): (target, mode)
            for target, mode, package in build_jobs
        }
        for future in as_completed(futures):
            key = futures[future]
            built[key] = future.result()
    print(f"[CAPTURE] built {len(built)} example binaries")

    results: list[tuple[str, str, str]] = []
    for target in targets:
        if target in NOT_RENDERABLE:
            results.append((target, "NOT RUN", NOT_RENDERABLE[target]))
            print(f"[NOT RUN] {target}: {NOT_RENDERABLE[target]}")
            continue
        status, detail, _ = test_target(repo_root, out_dir, target, built)
        results.append((target, status, detail))
        print(f"[{status}] {target}: {detail}")

    passed = sum(1 for _, status, _ in results if status == "PASS")
    failed = sum(1 for _, status, _ in results if status == "FAIL")
    not_run = sum(1 for _, status, _ in results if status == "NOT RUN")
    print(f"[CAPTURE] summary: {passed} passed, {failed} failed, {not_run} not run")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
