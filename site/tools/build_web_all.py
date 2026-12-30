#!/usr/bin/env python3
"""Build examples for the web and stage the wasm files into the Docusaurus site.

Usage:
    python site/tools/build_web_all.py [release] [--out site] [only <name>...]

Examples:
    python site/tools/build_web_all.py release
    python site/tools/build_web_all.py release only triangle cube

Requires Odin on PATH and the staged site files from
`node site/tools/prep_examples.mjs`. Each browser-buildable example is built
with `examples/build.py <name> web [release]` for WebGPU and staged as
site/static/examples/<name>/webgpu_<name>.wasm. Examples with a WebGL2 target
are built a second time with `-define:GPU_DEFAULT_BACKEND=GL` and staged as
webgl_<name>.wasm.
"""

import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

WEBGL_DEFINE_ARGS = ["-define:GPU_DEFAULT_BACKEND=GL"]


def wasm_filename(backend, name):
    stem = name.replace("/", "_").replace("\\", "_")
    return f"{backend}_{stem}.wasm"


def usage():
    print(
        "Usage: python site/tools/build_web_all.py [release] [--out site] "
        "[only <name>...]"
    )


def list_examples(prep_script, flag, root):
    try:
        result = subprocess.run(
            ["node", str(prep_script), flag],
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        print(f"[SITE] --- Error listing examples: {exc}")
        return None
    if result.returncode != 0:
        detail = (result.stderr or "").strip() or f"exit {result.returncode}"
        print(f"[SITE] --- Error listing examples: {detail}")
        return None
    return [line.strip() for line in (result.stdout or "").splitlines() if line.strip()]


def build_example(build_script, examples_dir, name, mode, extra_args):
    command = [sys.executable, str(build_script), name, "web"]
    if mode:
        command.append(mode)
    command.extend(extra_args)
    try:
        result = subprocess.run(command, cwd=str(examples_dir))
        return result.returncode == 0
    except OSError as exc:
        print(f"[SITE] --- Error building '{name}': {exc}")
        return False


def stage_example(site_dir, examples_dir, name, filename):
    wasm = examples_dir / "build" / "app.wasm"
    if not wasm.is_file():
        print(f"[SITE] --- Missing {wasm} after building '{name}'")
        return False
    destination_dir = site_dir / "static" / "examples" / name
    destination = destination_dir / filename
    try:
        destination_dir.mkdir(parents=True, exist_ok=True)
        if destination.exists():
            destination.unlink()
        shutil.move(str(wasm), str(destination))
    except OSError as exc:
        print(f"[SITE] --- Error staging '{name}': {exc}")
        return False
    print(f"[SITE] --- Staged static/examples/{name}/{filename}")
    return True


def main():
    root = Path(__file__).resolve().parents[2]
    mode = ""
    out_arg = "site"
    only = []

    index = 1
    while index < len(sys.argv):
        arg = sys.argv[index]
        lower = arg.lower()
        if lower in ("-h", "--help"):
            usage()
            return 0
        if lower == "release":
            mode = "release"
        elif lower == "--out":
            index += 1
            if index >= len(sys.argv):
                print("[SITE] --- Error: --out requires a directory")
                return 1
            out_arg = sys.argv[index]
        elif lower == "only":
            pass
        else:
            only.append(arg)
        index += 1

    prep_script = root / "site" / "tools" / "prep_examples.mjs"
    if only:
        names = only
    else:
        names = list_examples(prep_script, "--list", root)
        if names is None:
            return 1

    webgl_names = list_examples(prep_script, "--list-webgl", root)
    if webgl_names is None:
        return 1
    webgl_set = set(webgl_names)

    site_dir = root / out_arg
    examples_dir = root / "examples"
    build_script = examples_dir / "build.py"
    failed = []
    built = 0
    webgl_built = 0

    for name in names:
        print(f"[SITE] --- Building '{name}' for web (WebGPU)...")
        if not build_example(build_script, examples_dir, name, mode, []):
            failed.append(name)
            continue
        if not stage_example(site_dir, examples_dir, name, wasm_filename("webgpu", name)):
            failed.append(name)
            continue
        built += 1

        if name in webgl_set:
            print(f"[SITE] --- Building '{name}' for web (WebGL2)...")
            if not build_example(build_script, examples_dir, name, mode, WEBGL_DEFINE_ARGS):
                failed.append(f"{name} (webgl)")
                continue
            if not stage_example(site_dir, examples_dir, name, wasm_filename("webgl", name)):
                failed.append(f"{name} (webgl)")
                continue
            webgl_built += 1

    print(
        f"[SITE] --- Done: {built} webgpu built, {webgl_built} webgl built, "
        f"{len(failed)} failed."
    )
    if failed:
        print(f"[SITE] --- Failed: {' '.join(failed)}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
