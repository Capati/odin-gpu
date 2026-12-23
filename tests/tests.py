#!/usr/bin/env python3
"""Runs the Odin test packages in this repository.

Usage:
    python tests/tests.py [path]

With a path, scans only that directory (recursively). Without arguments,
scans the default test trees and runs the atomic-access vet check on gpu.
Every directory containing a `*_tests.odin` file is run with `odin test`.
"""

import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

DEFAULT_TARGETS = (
    "tests",
    "examples/games/summit/tests",
    "utils/gltf",
    "utils/tiled",
    "utils/tobj",
)


def _display(path, root):
    try:
        return path.relative_to(root).as_posix()
    except ValueError:
        return str(path)


def _find_test_packages(target):
    if not target.is_dir():
        return []
    packages = {path.parent for path in target.rglob("*_tests.odin")}
    return sorted(packages, key=lambda path: path.as_posix())


def main():
    root = Path(__file__).resolve().parent.parent
    failed = []

    def run_command(label, command):
        try:
            result = subprocess.run(command, cwd=str(root))
            code = result.returncode
        except OSError as exc:
            print(f"{label}: {exc}", file=sys.stderr)
            code = 1
        if code != 0:
            failed.append(label)

    if len(sys.argv) > 1:
        raw_target = Path(sys.argv[1])
        target = raw_target if raw_target.is_absolute() else root / raw_target
        targets = (target.resolve(),)
        check_gpu = False
    else:
        targets = tuple(root / target for target in DEFAULT_TARGETS)
        check_gpu = True

    for target in targets:
        for package in _find_test_packages(target):
            label = _display(package, root)
            print(f"=== {label}")
            run_command(label, ["odin", "test", str(package)])

    if check_gpu:
        print("=== -vet-atomic-access gpu")
        run_command(
            "gpu (vet-atomic-access)",
            ["odin", "check", "gpu", "-no-entry-point", "-vet-atomic-access"],
        )

    if failed:
        print()
        print(f"{len(failed)} packages failed")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
