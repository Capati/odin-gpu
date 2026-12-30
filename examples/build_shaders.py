#!/usr/bin/env python3
"""Builds the offline `.odsp` shader packages for the examples.

Each runnable example keeps its WGSL sources in `<example>/shaders/` together
with the corresponding `.odsp` packages. Packages carry SPIR-V plus the WGSL
payload and are loaded on Vulkan when the example is built with
`-define:ODIN_SHADER_PACKAGE=true`.

Usage:
    python examples/build_shaders.py [example ...]

With no arguments every example `shaders/` directory is processed.
"""

import os
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

def main():
    repo_root = Path(__file__).resolve().parent.parent
    examples_dir = repo_root / "examples"
    build_dir = examples_dir / "build"
    build_dir.mkdir(exist_ok=True)
    exe_suffix = ".exe" if os.name == "nt" else ""
    wgslc = build_dir / f"wgslc{exe_suffix}"

    requested = sys.argv[1:]
    if requested:
        targets = sorted({name.replace("\\", "/").strip("/") for name in requested})
        missing = [name for name in targets if not (examples_dir / name / "shaders").is_dir()]
        if missing:
            print(f"build_shaders: no shaders directory for: {', '.join(missing)}", file=sys.stderr)
            return 1
    else:
        shader_dirs = sorted(
            path.parent
            for path in examples_dir.rglob("shaders")
            if path.is_dir()
            and "build" not in path.parts
            and "temp" not in path.parts
        )
        targets = [path.relative_to(examples_dir).as_posix() for path in shader_dirs]

    print(f"[SHADERS] Building wgslc -> {wgslc}")
    result = subprocess.run(
        [
            "odin",
            "build",
            os.path.join("gpu", "shader", "cmd", "wgslc"),
            f"-out:{wgslc}",
        ],
        cwd=repo_root,
    )
    if result.returncode != 0:
        print("[SHADERS] Failed to build wgslc", file=sys.stderr)
        return result.returncode

    built = 0
    for target in targets:
        shaders_dir = examples_dir / target / "shaders"
        if not shaders_dir.is_dir():
            continue
        print(f"[SHADERS] {target}")
        for wgsl in sorted(shaders_dir.glob("*.wgsl")):
            odsp = wgsl.with_suffix(".odsp")
            rel_wgsl = wgsl.relative_to(repo_root)
            rel_odsp = odsp.relative_to(repo_root)
            result = subprocess.run(
                [
                    str(wgslc),
                    "--package",
                    "--spirv",
                    str(rel_wgsl),
                    "--o",
                    str(rel_odsp),
                ],
                cwd=repo_root,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            if result.returncode == 0:
                print(f"  {wgsl.name} -> {odsp.name}")
                built += 1
                continue
            message = (result.stderr or result.stdout).strip()
            print(f"  FAIL {wgsl.name}: {message}", file=sys.stderr)
            return 1

    print(f"[SHADERS] Built {built} packages")
    return 0


if __name__ == "__main__":
    sys.exit(main())
