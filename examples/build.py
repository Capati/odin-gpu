#!/usr/bin/env python3
"""Builds one odin-gpu example for native or WebAssembly targets.

Usage:
    python build.py folder_name [release] [run] [clean] [web] [measure]

Options:
    release  : Build in release mode
    run      : Run the executable after building
    clean    : Clean build artifacts before building
    web      : Build for WebAssembly
    measure  : Compile in the frame-time instrument

Any other argument is forwarded verbatim to `odin build`, so compiler flags
such as `-define:USE_SRGB=true` can be passed directly. The script always
operates from the examples directory so artifacts land in examples/build.
"""

import os
import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

INITIAL_MEMORY_BYTES = 2000 * 65536
MAX_MEMORY_BYTES = 65536 * 65536


def _odin_root():
    try:
        result = subprocess.run(
            ["odin", "root"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
        )
    except OSError:
        return ""
    if result.returncode != 0:
        return ""
    root = (result.stdout or "").strip().strip('"')
    return root.rstrip("\\/")


def _build_args(release_mode, web_build):
    if web_build:
        if release_mode:
            return ["-o:size", "-disable-assert", "-no-bounds-check"]
        return ["-debug"]
    if release_mode:
        args = ["-o:speed", "-disable-assert", "-no-bounds-check"]
        if os.name == "nt":
            args.append("-subsystem:windows")
        return args
    return ["-debug"]


def main():
    if len(sys.argv) < 2 or not sys.argv[1]:
        print("[BUILD] --- Error: Please provide a folder name to build")
        print("[BUILD] --- Usage: build.py folder_name [release] [run] [clean] [web]")
        print("[BUILD] --- Options:")
        print("[BUILD] ---   release  : Build in release mode")
        print("[BUILD] ---   run      : Run the executable after building")
        print("[BUILD] ---   clean    : Clean build artifacts before building")
        print("[BUILD] ---   web      : Build for WebAssembly")
        return 1

    examples_dir = Path(__file__).resolve().parent
    os.chdir(examples_dir)

    raw_target = sys.argv[1]
    target = raw_target.replace("\\", "/").strip().rstrip("/")
    if target.startswith("./"):
        target = target[2:]
    if target.startswith("examples/") and not (examples_dir / target).exists():
        candidate = target[len("examples/"):]
        if (examples_dir / candidate).exists():
            target = candidate

    release_mode = False
    run_after_build = False
    clean_build = False
    web_build = False
    additional_args = []

    for arg in sys.argv[2:]:
        lower = arg.lower()
        if lower == "release":
            release_mode = True
        elif lower == "run":
            run_after_build = True
        elif lower == "clean":
            clean_build = True
        elif lower == "web":
            web_build = True
        elif lower == "measure":
            # Must name the config, not itself: forwarding `measure` verbatim
            # would lose the frame-time instrument. See framework/frame_time.odin.
            additional_args.append("-define:MEASURE_FRAME_TIME=true")
        else:
            # Forward unrecognized arguments straight through to the Odin CLI.
            additional_args.append(arg)

    mode = "RELEASE" if release_mode else "DEBUG"
    args = _build_args(release_mode, web_build)
    build_dir = Path("build")
    target_name = target.replace("/", "_").replace("\\", "_")
    exe_suffix = ".exe" if os.name == "nt" else ""

    # Nested targets keep their path segments in the artifact name, so
    # `group/example` builds `group_example.exe`, not `example.exe`.

    if clean_build:
        print("[BUILD] --- Cleaning artifacts...")
        for pattern in ("*.exe", "*.pdb", "*.wasm"):
            for path in build_dir.glob(pattern):
                try:
                    if path.is_file():
                        path.unlink()
                except OSError:
                    pass
        for name in ("odin.js", "utils.js"):
            try:
                (build_dir / name).unlink()
            except OSError:
                pass

    error_occurred = False

    if web_build:
        print(f"[BUILD] --- Building '{target_name}' for web in {mode} mode...")
        command = [
            "odin",
            "build",
            f"./{target}",
            f"-out:{build_dir / 'app.wasm'}",
            *args,
            *additional_args,
            "-target:js_wasm32",
            (
                "-extra-linker-flags:--export-table --import-memory "
                f"--initial-memory={INITIAL_MEMORY_BYTES} "
                f"--max-memory={MAX_MEMORY_BYTES}"
            ),
        ]
        try:
            result = subprocess.run(command)
            code = result.returncode
        except OSError as exc:
            print(f"[BUILD] --- Error building '{target_name}' for web: {exc}")
            code = 1
        if code != 0:
            print(f"[BUILD] --- Error building '{target_name}' for web")
            error_occurred = True
        else:
            wasm_src = examples_dir.parent / "gpu" / "wasm"
            if wasm_src.exists():
                try:
                    shutil.copytree(wasm_src, build_dir, dirs_exist_ok=True)
                except OSError as exc:
                    print(f"[BUILD] --- Error copying wasm runtime files: {exc}")
            print("[BUILD] --- Web build completed successfully.")
    else:
        print(f"[BUILD] --- Building '{target_name}' in {mode} mode...")
        artifact = build_dir / f"{target_name}{exe_suffix}"
        command = [
            "odin",
            "build",
            f"./{target}",
            *args,
            *additional_args,
            f"-out:{artifact}",
        ]
        try:
            result = subprocess.run(command)
            code = result.returncode
        except OSError as exc:
            print(f"[BUILD] --- Error building '{target_name}': {exc}")
            code = 1
        if code != 0:
            print(f"[BUILD] --- Error building '{target_name}'")
            error_occurred = True
        else:
            # The window layer links SDL3, so the runtime library has to sit next to
            # the executable. Odin ships it with the bindings.
            odin_root = _odin_root()
            if odin_root:
                sdl3_dll = Path(odin_root) / "vendor" / "sdl3" / "SDL3.dll"
                if sdl3_dll.is_file():
                    try:
                        shutil.copy2(sdl3_dll, build_dir / "SDL3.dll")
                    except OSError:
                        pass

    if error_occurred:
        print("[BUILD] --- Build process failed.")
        return 1

    print("[BUILD] --- Build process completed successfully.")

    if run_after_build:
        if web_build:
            print("[BUILD] --- Note: Cannot automatically run web builds. Please serve the build folder.")
        else:
            print(f"[BUILD] --- Running {target_name}...")
            exe = (build_dir / f"{target_name}{exe_suffix}").resolve()
            try:
                result = subprocess.run([str(exe)], cwd=str(build_dir.resolve()))
                return result.returncode
            except OSError as exc:
                print(f"[BUILD] --- Error running '{target_name}': {exc}")
                return 1

    return 0


if __name__ == "__main__":
    sys.exit(main())
