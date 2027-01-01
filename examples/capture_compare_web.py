#!/usr/bin/env python3
"""Runs every browser example with shader packages off and on and compares captures.

The browser counterpart to `examples/capture_compare.py`. Each example is built
as WebAssembly for WebGPU and/or WebGL2 in debug mode twice: without and with
`-define:ODIN_SHADER_PACKAGE=true`. Every build also passes
`-define:ODIN_CAPTURE=true`, enabling deterministic seeding and hiding live
measurement fields in the browser framework.

A local HTTP server serves the ignored `examples/build` directory to headless
Chrome, driven by `examples/tools/web_capture_runner.mjs` through
`examples/tools/web_capture_harness.html`. The harness advances a fixed virtual
clock for 8 frames and captures a 640x360 screenshot; the WGSL and package
screenshots must match byte-for-byte.

Usage:
    python examples/capture_compare_web.py [--backend webgpu|webgl|all]
                                           [--no-build] [example ...]

Set `CHROME` to the Chrome/Chromium executable if it is not found automatically.
"""

from __future__ import annotations

import argparse
import concurrent.futures
import functools
import hashlib
import http.server
import json
import os
import shutil
import subprocess
import sys
import threading
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

WIDTH = 640
HEIGHT = 360
FRAMES = 8
INITIAL_MEMORY = 2000 * 65536
MAX_MEMORY = 65536 * 65536
DEFAULT_WORKERS = max(1, min(4, os.cpu_count() or 1))
RUNTIME_SCRIPTS = ("odin.js", "webgl.js", "webgpu.js", "utils.js")


def list_examples(root: Path, prep_script: Path, flag: str) -> list[str]:
    result = subprocess.run(
        ["node", str(prep_script), flag],
        cwd=root,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
        check=True,
    )
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def build_one(
    root: Path,
    build_dir: Path,
    name: str,
    backend: str,
    mode: str,
) -> tuple[str, str, str, int, str]:
    package = "true" if mode == "package" else "false"
    out = build_dir / f"{name}_{backend}_{mode}.wasm"
    command = [
        "odin",
        "build",
        f"./examples/{name}",
        f"-out:{out}",
        "-debug",
        f"-define:ODIN_SHADER_PACKAGE={package}",
        "-target:js_wasm32",
        "-define:ODIN_CAPTURE=true",
        (
            "-extra-linker-flags:--export-table --import-memory "
            f"--initial-memory={INITIAL_MEMORY} --max-memory={MAX_MEMORY}"
        ),
    ]
    if backend == "webgl":
        command.append("-define:GPU_DEFAULT_BACKEND=GL")
    try:
        result = subprocess.run(
            command,
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        return name, backend, mode, 1, f"failed to run odin: {exc}"
    return name, backend, mode, result.returncode, result.stdout or ""


def prepare_web_root(
    root: Path,
    examples_dir: Path,
    build_dir: Path,
) -> None:
    build_dir.mkdir(parents=True, exist_ok=True)
    src_harness = examples_dir / "tools" / "web_capture_harness.html"
    shutil.copy2(src_harness, build_dir / "harness.html")
    wasm_dir = root / "gpu" / "wasm"
    for name in RUNTIME_SCRIPTS:
        shutil.copy2(wasm_dir / name, build_dir / name)


class QuietHandler(http.server.SimpleHTTPRequestHandler):
    def log_message(self, format: str, *args: object) -> None:
        pass


class CaptureServer:
    def __init__(self, directory: Path):
        handler = functools.partial(QuietHandler, directory=str(directory))
        self.httpd = http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler)
        self.port = self.httpd.server_address[1]
        self.thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)
        self.thread.start()

    def close(self) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()


def capture_one(
    root: Path,
    runner: Path,
    out_dir: Path,
    port: int,
    name: str,
    backend: str,
    mode: str,
) -> tuple[str, str, str, bool, str, str | None]:
    shot = out_dir / f"{name}_{backend}_{mode}.png"
    shot.parent.mkdir(parents=True, exist_ok=True)
    try:
        shot.unlink()
    except FileNotFoundError:
        pass
    wasm = f"web_harness/{name}_{backend}_{mode}.wasm"
    url = (
        f"http://127.0.0.1:{port}/harness.html"
        f"?wasm={wasm}&backend={backend}&frames={FRAMES}"
    )
    try:
        result = subprocess.run(
            ["node", str(runner), "one", url, str(shot)],
            cwd=root,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
            timeout=120,
        )
    except subprocess.TimeoutExpired:
        return name, backend, mode, False, "runner timed out", None
    except OSError as exc:
        return name, backend, mode, False, f"failed to run node: {exc}", None
    if result.returncode != 0:
        return name, backend, mode, False, result.stdout + result.stderr, None
    try:
        payload = json.loads(result.stdout)
    except Exception as exc:
        return name, backend, mode, False, f"bad runner output: {exc}: {result.stdout}", None
    if not payload.get("ok"):
        return name, backend, mode, False, json.dumps(payload), None
    if not shot.is_file():
        return name, backend, mode, False, "screenshot missing", None
    digest = hashlib.sha256(shot.read_bytes()).hexdigest()
    return name, backend, mode, True, "", digest


def main() -> int:
    repo_root = Path(__file__).resolve().parent.parent
    examples_dir = repo_root / "examples"
    build_dir = examples_dir / "build"
    wasm_dir = build_dir / "web_harness"
    out_dir = build_dir / "web_capture"
    runner = examples_dir / "tools" / "web_capture_runner.mjs"
    prep_script = repo_root / "site" / "tools" / "prep_examples.mjs"

    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--backend",
        choices=("webgpu", "webgl", "all"),
        default="all",
    )
    parser.add_argument("--no-build", action="store_true")
    parser.add_argument("--jobs", type=int, default=DEFAULT_WORKERS)
    parser.add_argument("examples", nargs="*")
    args = parser.parse_args()

    backends = ["webgpu", "webgl"] if args.backend == "all" else [args.backend]
    by_backend: dict[str, list[str]] = {}
    for backend in backends:
        flag = "--list-webgl" if backend == "webgl" else "--list"
        names = list_examples(repo_root, prep_script, flag)
        if args.examples:
            names = [name for name in names if name in set(args.examples)]
        by_backend[backend] = names

    if not args.no_build:
        wasm_dir.mkdir(parents=True, exist_ok=True)
        jobs = [
            (name, backend, mode)
            for backend, names in by_backend.items()
            for name in names
            for mode in ("wgsl", "package")
        ]
        failures = []
        print(f"[CAPTURE-WEB] building {len(jobs)} wasm modules with ODIN_CAPTURE=true")
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
            futures = [
                pool.submit(build_one, repo_root, wasm_dir, name, backend, mode)
                for name, backend, mode in jobs
            ]
            for future in concurrent.futures.as_completed(futures):
                name, backend, mode, code, log = future.result()
                if code != 0:
                    failures.append((name, backend, mode, log))
                    print(f"[BUILD FAIL] {backend} {mode} {name}")
        if failures:
            for name, backend, mode, log in failures:
                print(f"--- {backend} {mode} {name} ---")
                print(log)
            print(f"[CAPTURE-WEB] build failed: {len(failures)}/{len(jobs)}")
            return 1
        print(f"[CAPTURE-WEB] built {len(jobs)} wasm modules")

    prepare_web_root(repo_root, examples_dir, build_dir)
    server = CaptureServer(build_dir)
    failed = False
    try:
        for backend in backends:
            names = by_backend[backend]
            jobs = [
                (name, backend, mode)
                for name in names
                for mode in ("wgsl", "package")
            ]
            results: dict[tuple[str, str], tuple[bool, str, str | None]] = {}
            with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
                futures = {
                    pool.submit(
                        capture_one,
                        repo_root,
                        runner,
                        out_dir,
                        server.port,
                        name,
                        backend,
                        mode,
                    ): (name, mode)
                    for name, backend, mode in jobs
                }
                for future in concurrent.futures.as_completed(futures):
                    name, _backend, mode, ok, detail, digest = future.result()
                    results[(name, mode)] = (ok, detail, digest)
                    if not ok:
                        print(f"[RUN FAIL] {backend} {name} {mode}: {detail}")

            passed = 0
            diff = 0
            run_failed = 0
            for name in names:
                wgsl = results.get((name, "wgsl"))
                package = results.get((name, "package"))
                if not wgsl or not package or not wgsl[0] or not package[0]:
                    run_failed += 1
                    print(f"[RUNFAIL] {backend} {name}")
                    continue
                if wgsl[2] == package[2]:
                    passed += 1
                    print(f"[PASS] {backend} {name}: {wgsl[2][:16]}")
                else:
                    diff += 1
                    print(
                        f"[DIFF] {backend} {name}: "
                        f"wgsl={wgsl[2][:16]} package={package[2][:16]}"
                    )
            print(
                f"[CAPTURE-WEB] backend={backend}: {passed} passed, "
                f"{diff} diff, {run_failed} run-failed, {len(names)} total"
            )
            if diff or run_failed:
                failed = True
    finally:
        server.close()
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
