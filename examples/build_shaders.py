#!/usr/bin/env python3
"""Builds the offline `.odsp` shader packages for the examples.

Each runnable example keeps its WGSL sources in `<example>/shaders/` together
with the corresponding `.odsp` packages. Packages carry SPIR-V, GLSL, DXBC and
the WGSL payload when the compiler supports each target. DXBC is compiled with
FXC when it is available; otherwise existing DXBC payloads are preserved from
the committed package while SPIR-V and GLSL are still rebuilt.

Usage:
    python examples/build_shaders.py [example ...]

With no arguments every example `shaders/` directory is processed.
"""

import os
import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def find_fxc() -> str | None:
    """Locates FXC from FXC, PATH, or the installed Windows SDK."""
    env = os.environ.get("FXC", "").strip()
    if env:
        # An explicit FXC override is authoritative so callers can force the
        # no-FXC/preserve-existing-DXBC path by pointing it at a missing tool.
        path = Path(env)
        if path.is_file():
            return str(path)
        return shutil.which(env)

    for name in ("fxc.exe", "fxc"):
        resolved = shutil.which(name)
        if resolved:
            return resolved

    if os.name != "nt":
        return None

    roots = []
    env_sdk = os.environ.get("WindowsSdkDir", "").strip()
    if env_sdk:
        roots.append(Path(env_sdk))
    for var in ("ProgramFiles(x86)", "ProgramFiles"):
        base = os.environ.get(var, "").strip()
        if base:
            roots.append(Path(base) / "Windows Kits" / "10")

    candidates = []
    for root in roots:
        for arch in ("x64", "x86"):
            candidates.extend(root.glob(f"bin/*/{arch}/fxc.exe"))
    candidates = [path for path in candidates if path.is_file()]
    if not candidates:
        return None
    candidates.sort(key=lambda path: str(path))
    return str(candidates[-1])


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

    fxc = find_fxc()
    child_env = os.environ.copy()
    if fxc:
        child_env["FXC"] = fxc
        print(f"[SHADERS] Using FXC: {fxc}")
    else:
        print(
            "[SHADERS] FXC not found; rebuilding SPIR-V/GLSL and preserving "
            "existing DXBC payloads",
            file=sys.stderr,
        )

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
            command = [
                str(wgslc),
                "--package",
                "--spirv",
                "--glsl",
                "--glsl-target",
                "gl_4_5",
                "--skip-unsupported",
            ]
            if fxc:
                command.append("--dxbc")
            elif odsp.is_file():
                command.extend(["--reuse-dxbc", str(rel_odsp)])
            command.extend([str(rel_wgsl), "--o", str(rel_odsp)])

            result = subprocess.run(
                command,
                cwd=repo_root,
                env=child_env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            if result.returncode == 0:
                print(f"  {wgsl.name} -> {odsp.name}")
                if result.stderr.strip():
                    for line in result.stderr.strip().splitlines():
                        print(f"    {line}")
                built += 1
                continue
            message = (result.stderr or result.stdout).strip()
            print(f"  FAIL {wgsl.name}: {message}", file=sys.stderr)
            return 1

    print(f"[SHADERS] Built {built} packages")
    return 0


if __name__ == "__main__":
    sys.exit(main())
