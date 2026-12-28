#!/usr/bin/env python3
"""Runs the strict checks for every target the release has to keep green.

The vet flags are the ones the package promises: `-vet -vet-style
-strict-style -vet-using-param -warnings-as-errors`. Both the release and the
debug configuration are checked, because debug-only code (the tracking
allocator, the frame probes) is compiled out of a plain `odin check` and would
otherwise only break when an example is built.
"""

import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def main():
    root = Path(__file__).resolve().parent.parent
    vet_flags = [
        "-vet",
        "-vet-style",
        "-strict-style",
        "-vet-using-param",
        "-warnings-as-errors",
        "-no-entry-point",
    ]
    failed = []

    def run_command(label, command):
        try:
            result = subprocess.run(command, cwd=str(root))
            code = result.returncode
        except OSError as exc:
            print(f"[check] {label}: {exc}", file=sys.stderr)
            code = 1
        if code != 0:
            failed.append(label)

    run_command("release", ["odin", "check", "gpu", *vet_flags])
    run_command("debug", ["odin", "check", "gpu", *vet_flags, "-debug"])
    run_command("js", ["odin", "check", "gpu", "-target:js_wasm32", "-no-entry-point"])
    run_command("js-backend", ["node", "gpu/wasm/check_js_backend.mjs"])
    run_command("webgl-backend", ["node", "gpu/lib/gl/tools/check_webgl_backend.mjs"])

    for script in ("gpu/wasm/webgl.js", "gpu/wasm/odin.js", "gpu/wasm/webgpu.js"):
        run_command(f"syntax:{script}", ["node", "--check", script])

    if failed:
        print(f"[check] failed: {', '.join(failed)}")
        return 1

    print("[check] gpu is green (release, debug, js)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
