#!/usr/bin/env python3
"""Runs the Odin test packages in this repository.

Usage:
    python tests/tests.py [path] [--cdb] [--define:NAME=VALUE ...]
                          [--cdb-timeout SECONDS]

With a path, scans only that directory (recursively). Without arguments,
scans the default test trees and runs the atomic-access vet check on gpu.
Every directory containing a `*_tests.odin` file is run with `odin test`.

Direct3D 11 debug-layer enforcement
-----------------------------------
On Windows focused D3D11 test runs are built as test executables with `-debug`
and run under `cdb.exe` instead of directly. A run is D3D11 when its path
contains a `d3d11` segment or a define selects the D3D11 backend
(`GPU_DEFAULT_BACKEND=DX11`), and it is focused when `ODIN_TEST_NAMES` is
supplied. The debugger log is scanned for `D3D11 ERROR/WARNING` and
`DXGI ERROR/WARNING` lines and any match fails the package; a missing cdb.exe
is also a failure for a cdb run. Pass `--cdb` to run any package explicitly
under cdb. Logs and test executables are kept under `tests/build/cdb/`. Each
cdb run is bounded by `--cdb-timeout` (default 120 seconds).

CTS tests stay on their direct `odin test` path (the CTS package is excluded
from automatic cdb wrapping). Full D3D11 suites also stay on the fast path
unless `--cdb` is explicit: cdb debugging is much slower for whole suites (52
D3D11 tests take ~93s under cdb versus ~3s directly).
"""

import os
import platform
import re
import shutil
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)

DEFAULT_TARGETS = (
    "tests",
    "utils/gltf",
    "utils/libktx",
    "utils/tiled",
    "utils/tobj",
)

DEBUG_MESSAGE_RE = re.compile(r"\b(D3D11|DXGI)\s+(ERROR|WARNING)\s*:(.*)", re.IGNORECASE)


def _display(path, root):
    try:
        return path.relative_to(root).as_posix()
    except ValueError:
        return str(path)


def _find_test_packages(target):
    if not target.is_dir():
        return []
    packages = {path.parent for path in target.rglob("*_tests.odin")}
    # Directories such as tests/cts use the singular `*_test.odin` suffix;
    # include them when named explicitly (the recursive default scan keeps its
    # existing `*_tests.odin` package set).
    if any(target.glob("*_test.odin")):
        packages.add(target)
    return sorted(packages, key=lambda path: path.as_posix())


def _find_cdb():
    """Returns the cdb.exe path, or None when Windows debugging tools are absent."""
    override = os.environ.get("CDB_PATH")
    if override and Path(override).is_file():
        return override
    found = shutil.which("cdb.exe") or shutil.which("cdb")
    if found:
        return found
    if os.name != "nt":
        return None
    machine = platform.machine().lower()
    arch_candidates = ["arm64", "x64", "x86"] if machine in ("arm64", "aarch64") else ["x64", "x86"]
    roots = [
        os.environ.get("ProgramFiles(x86)"),
        os.environ.get("ProgramFiles"),
    ]
    for root in roots:
        if not root:
            continue
        for arch in arch_candidates:
            candidate = Path(root) / "Windows Kits" / "10" / "Debuggers" / arch / "cdb.exe"
            if candidate.is_file():
                return str(candidate)
    return None


def _uses_d3d11(label, defines):
    lowered = label.lower()
    if any(part == "d3d11" for part in lowered.replace("\\", "/").split("/")):
        return True
    for define in defines:
        value = define.lower()
        if "define:cts_use_d3d11=true" in value:
            return True
        if "define:gpu_default_backend=dx11" in value:
            return True
        if "define:gpu_default_backend=d3d11" in value:
            return True
    return False


def _has_test_selection(defines):
    for define in defines:
        if "define:odin_test_names=" in define.lower():
            return True
    return False


def _parse_debug_messages(text):
    messages = []
    for line in text.splitlines():
        match = DEBUG_MESSAGE_RE.search(line)
        if match:
            messages.append(f"{match.group(1).upper()} {match.group(2).upper()}:{match.group(3)}")
    return messages


def _run_plain(label, package, defines, root):
    command = ["odin", "test", str(package), *defines]
    try:
        result = subprocess.run(command, cwd=str(root))
        return result.returncode
    except OSError as exc:
        print(f"{label}: {exc}", file=sys.stderr)
        return 1


def _run_under_cdb(label, package, defines, root, timeout):
    cdb = _find_cdb()
    if cdb is None:
        print(
            f"{label}: cdb.exe not found; install the Windows SDK Debugging Tools "
            "(or set CDB_PATH). D3D11 tests must run under cdb so debug-layer "
            "errors/warnings fail the run.",
            file=sys.stderr,
        )
        return 1

    out_dir = root / "tests" / "build" / "cdb"
    out_dir.mkdir(parents=True, exist_ok=True)
    stem = re.sub(r"[^A-Za-z0-9_.-]+", "_", label)
    exe = out_dir / f"{stem}.exe"
    log = out_dir / f"{stem}.cdb.log"

    build_cmd = [
        "odin",
        "build",
        str(package),
        "-build-mode:test",
        "-debug",
        *defines,
        f"-out:{exe}",
    ]
    try:
        build = subprocess.run(
            build_cmd,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        print(f"{label}: {exc}", file=sys.stderr)
        return 1
    if build.returncode != 0:
        print(build.stdout)
        return build.returncode
    if not exe.is_file():
        print(f"{label}: test executable was not produced at {exe}", file=sys.stderr)
        return 1

    try:
        log.unlink()
    except OSError:
        pass

    command = [cdb, "-g", "-G", "-logo", str(log), str(exe)]
    timed_out = False
    try:
        proc = subprocess.Popen(
            command,
            cwd=str(root),
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
        try:
            stdout, stderr = proc.communicate(timeout=timeout)
            returncode = proc.returncode
        except subprocess.TimeoutExpired:
            timed_out = True
            proc.kill()
            try:
                stdout, stderr = proc.communicate(timeout=5)
            except subprocess.TimeoutExpired:
                stdout, stderr = "", ""
            # Make sure the debugged test process does not outlive the debugger.
            if os.name == "nt":
                subprocess.run(
                    ["taskkill", "/F", "/IM", exe.name],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            returncode = 1
    except OSError as exc:
        print(f"{label}: {exc}", file=sys.stderr)
        return 1

    # Odin's test runner writes its progress/results to stderr; cdb's own
    # module-load/natvis chatter is on stdout and is only useful on failure.
    if stderr:
        sys.stdout.write(stderr)
    debug_messages = []
    try:
        debug_messages = _parse_debug_messages(log.read_text(encoding="utf-8", errors="replace"))
    except OSError:
        pass

    failed = timed_out or returncode != 0 or bool(debug_messages)
    if timed_out:
        print(
            f"{label}: cdb timed out after {timeout:g}s (possible debugger breakpoint, "
            f"exception or hang); see {log}",
            file=sys.stderr,
        )
    if debug_messages:
        print(f"{label}: D3D11/DXGI debug-layer messages reported:", file=sys.stderr)
        unique = sorted(set(debug_messages))
        for message in unique[:20]:
            count = debug_messages.count(message)
            suffix = f" (x{count})" if count > 1 else ""
            print(f"  {message.strip()}{suffix}", file=sys.stderr)
        if len(unique) > 20:
            print(f"  ... and {len(unique) - 20} more unique messages", file=sys.stderr)
        print(f"{label}: full debugger log: {log}", file=sys.stderr)
    elif failed and stdout:
        print(stdout)
    return 1 if failed else 0


def main():
    root = Path(__file__).resolve().parent.parent
    failed = []
    target_arg = None
    defines = []
    force_cdb = False
    cdb_timeout = 120.0

    args = sys.argv[1:]
    i = 0
    while i < len(args):
        arg = args[i]
        if arg == "--cdb":
            force_cdb = True
        elif arg == "--cdb-timeout":
            i += 1
            if i >= len(args):
                print("--cdb-timeout expects a number of seconds", file=sys.stderr)
                return 2
            try:
                cdb_timeout = float(args[i])
            except ValueError:
                print(f"invalid --cdb-timeout value: {args[i]}", file=sys.stderr)
                return 2
        elif arg.startswith("--define:"):
            defines.append("-" + arg[1:])
        elif arg.startswith("-define:"):
            defines.append(arg)
        elif arg.startswith("-"):
            print(f"unknown option: {arg}", file=sys.stderr)
            return 2
        elif target_arg is None:
            target_arg = arg
        else:
            print(f"unexpected argument: {arg}", file=sys.stderr)
            return 2
        i += 1

    if target_arg is not None:
        raw_target = Path(target_arg)
        target = raw_target if raw_target.is_absolute() else root / raw_target
        targets = (target.resolve(),)
        check_gpu = False
    else:
        targets = tuple(root / target for target in DEFAULT_TARGETS)
        check_gpu = True

    def run_package(label, package):
        # Focused D3D11 runs are wrapped automatically; full packages and CTS
        # stay on the fast path (cdb is very slow for whole suites).
        is_cts = any(part == "cts" for part in label.lower().replace("\\", "/").split("/"))
        use_cdb = os.name == "nt" and (
            force_cdb
            or (
                not is_cts
                and _uses_d3d11(label, defines)
                and _has_test_selection(defines)
            )
        )
        if use_cdb:
            print(f"=== {label} (cdb)")
            code = _run_under_cdb(label, package, defines, root, cdb_timeout)
        else:
            print(f"=== {label}")
            code = _run_plain(label, package, defines, root)
        if code != 0:
            failed.append(label)

    for target in targets:
        for package in _find_test_packages(target):
            run_package(_display(package, root), package)

    if check_gpu:
        print("=== -vet-atomic-access gpu")
        try:
            result = subprocess.run(
                ["odin", "check", "gpu", "-no-entry-point", "-vet-atomic-access"],
                cwd=str(root),
            )
            code = result.returncode
        except OSError as exc:
            print(f"gpu (vet-atomic-access): {exc}", file=sys.stderr)
            code = 1
        if code != 0:
            failed.append("gpu (vet-atomic-access)")

    if failed:
        print()
        print(f"{len(failed)} packages failed")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
