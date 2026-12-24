#!/usr/bin/env python3
"""Build every example for the web and stage each app.wasm into the showcase site.

Usage:
    python site/tools/build_web_all.py [release] [--out site] [only <name>...]

Examples:
    python site/tools/build_web_all.py release
    python site/tools/build_web_all.py release only triangle cube

Requires: odin on PATH, and staged site files
(`node site/tools/prep_examples.mjs`). Each example is built with
`examples/build.py <name> web [release]`, then examples/build/app.wasm is moved
to <out>/public/examples/<name>/app.wasm.
"""

import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def usage():
    print(
        "Usage: python site/tools/build_web_all.py [release] [--out site] "
        "[only <name>...]"
    )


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

    if only:
        names = only
    else:
        prep_script = root / "site" / "tools" / "prep_examples.mjs"
        try:
            result = subprocess.run(
                ["node", str(prep_script), "--list"],
                cwd=str(root),
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
        except OSError as exc:
            print(f"[SITE] --- Error listing examples: {exc}")
            return 1
        if result.returncode != 0:
            detail = (result.stderr or "").strip() or (
                f"exit {result.returncode}"
            )
            print(f"[SITE] --- Error listing examples: {detail}")
            return 1
        names = [
            line.strip()
            for line in (result.stdout or "").splitlines()
            if line.strip()
        ]

    site_dir = root / out_arg
    examples_dir = root / "examples"
    build_script = examples_dir / "build.py"
    failed = []
    built = 0

    for name in names:
        print(f"[SITE] --- Building '{name}' for web...")
        command = [sys.executable, str(build_script), name, "web"]
        if mode:
            command.append(mode)
        try:
            result = subprocess.run(command, cwd=str(examples_dir))
            code = result.returncode
        except OSError as exc:
            print(f"[SITE] --- Error building '{name}': {exc}")
            code = 1
        if code != 0:
            failed.append(name)
            continue

        wasm = examples_dir / "build" / "app.wasm"
        if not wasm.is_file():
            print(f"[SITE] --- Missing {wasm} after building '{name}'")
            failed.append(name)
            continue

        dest_dir = site_dir / "public" / "examples" / name
        dest = dest_dir / "app.wasm"
        try:
            dest_dir.mkdir(parents=True, exist_ok=True)
            if dest.exists():
                dest.unlink()
            shutil.move(str(wasm), str(dest))
        except OSError as exc:
            print(f"[SITE] --- Error staging '{name}': {exc}")
            failed.append(name)
            continue

        built += 1
        print(f"[SITE] --- Staged public/examples/{name}/app.wasm")

    print(f"[SITE] --- Done: {built} built, {len(failed)} failed.")
    if failed:
        print(f"[SITE] --- Failed: {' '.join(failed)}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
