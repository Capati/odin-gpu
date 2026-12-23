#!/usr/bin/env python3
"""Paced verification harness for the odin-gpu examples.

Runs the checks that matter after a backend change, in order, encoding the
failure modes a naive "build succeeded / exit code 0" pass misses.

  1. FRESHNESS. Every target is rebuilt with the frame-time instrument enabled,
     then each executable is verified to be newer than the newest source feeding
     it. A stale binary that still runs is indistinguishable from a correct one.
  2. PACING. Each example is built with `measure`, which compiles in
     examples/framework/frame_time.odin. That instrument reports the frame-time
     distribution (median/p95/max and a miss count) once per 120-frame window.
     The harness samples the report count on a fixed cadence, so "no new report
     since the last tick" is read as a stall. This proves the render loop is
     advancing frames and catches a minority-of-frames regression, which an
     average or an exit code hides completely.
  3. LIVENESS. Stalls are cross-checked against window responsiveness, and a
     stalled process is handed to cdb for a full thread stack dump so a hang is
     diagnosed in one command rather than by hand.

build.py is invoked with the examples directory pinned as the CWD, because it
resolves OUT to ./build relative to its caller. Invoked from the repository
root it writes to a build/ that has no assets/ and that nothing ever runs.

Debug is the default build mode. Release adds -disable-assert, which compiles
out every assert and bounds check in the backend. That makes release far more
sensitive to working directory and asset layout than debug, because the
assertions that would have caught a mis-rooted build or a missing file no
longer run -- a failure surfaces later as a crash or a corrupt frame instead of
as a message naming the cause.

Options:
  --targets NAMES        Example names to check; comma-separated or repeated.
                         Defaults to every directory under examples/ declaring
                         a main procedure.
  --pace-seconds N       Seconds between pacing samples (default 3).
  --pace-count N         Number of samples per target (default 5); the observed
                         window is pace-seconds * pace-count.
  --warmup-seconds N     Unprobed startup time (default 4). The instrument
                         discards its first 30 frames and then needs 120 more
                         before its first report, so this must exceed ~150 frames.
  --clean                Delete .exe/.pdb before building, forcing a from-scratch
                         compile.
  --skip-build           Reuse existing binaries. Freshness is still checked, so
                         this fails loudly if anything is stale.
  --skip-tests           Skip `odin test tests/unit` and `tests/vulkan` in debug
                         and -o:speed.
  --no-measure           Build without the frame-time instrument. Pacing then
                         degrades to responsiveness and CPU progression only,
                         which cannot detect a partial pacing regression.
  --release              Shorthand for `--modes release`.
  --modes MODES          Build modes to cover (default debug,release). Every
                         target is built, freshness-checked and paced once per
                         mode, with artifacts kept side by side as
                         build/<name>.debug.exe / build/<name>.release.exe.
  --cdb PATH             Path to cdb.exe for stall stack dumps.

Examples:
    python tests/harness/harness.py --clean
    python tests/harness/harness.py --targets two_cubes,microui --pace-seconds 4 --pace-count 8
    python tests/harness/harness.py --modes debug
"""

import argparse
import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


FAILURES = []
WARNINGS = []
BLOCKED = []

_FRAME_TIME = re.compile(r"FRAME_TIME ", re.IGNORECASE)
_FRAME_STATS = re.compile(
    r"frames=(\d+) median=([\d.]+) p95=([\d.]+) max=([\d.]+) miss=(\d+)",
    re.IGNORECASE,
)
_PROBLEM_PATTERNS = re.compile(
    r"VUID-|SYNC-|WRITE_AFTER_READ|READ_AFTER_WRITE|unprotected|runtime assertion|"
    r"panic:|Waiting for command buffers",
    re.IGNORECASE,
)
_BLOCK_PATTERN = re.compile(
    r"Failed to load file|no image loaders registered", re.IGNORECASE
)
_FRAMEWORK_IMPORT = re.compile(r'import\s+\w+\s+"\.\./framework"', re.IGNORECASE)
_MAIN_PATTERN = re.compile(r"^main\s*::", re.MULTILINE | re.IGNORECASE)


if os.name == "nt":
    import ctypes
    from ctypes import wintypes

    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _user32 = ctypes.WinDLL("user32", use_last_error=True)
    _psapi = ctypes.WinDLL("psapi", use_last_error=True)

    _kernel32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    _kernel32.OpenProcess.restype = wintypes.HANDLE
    _kernel32.CloseHandle.argtypes = [wintypes.HANDLE]
    _kernel32.CloseHandle.restype = wintypes.BOOL
    _kernel32.GetProcessTimes.argtypes = [
        wintypes.HANDLE,
        ctypes.POINTER(wintypes.FILETIME),
        ctypes.POINTER(wintypes.FILETIME),
        ctypes.POINTER(wintypes.FILETIME),
        ctypes.POINTER(wintypes.FILETIME),
    ]
    _kernel32.GetProcessTimes.restype = wintypes.BOOL
    _kernel32.QueryFullProcessImageNameW.argtypes = [
        wintypes.HANDLE,
        wintypes.DWORD,
        wintypes.LPWSTR,
        ctypes.POINTER(wintypes.DWORD),
    ]
    _kernel32.QueryFullProcessImageNameW.restype = wintypes.BOOL
    _kernel32.TerminateProcess.argtypes = [wintypes.HANDLE, wintypes.UINT]
    _kernel32.TerminateProcess.restype = wintypes.BOOL
    _psapi.EnumProcesses.argtypes = [
        ctypes.POINTER(wintypes.DWORD),
        wintypes.DWORD,
        ctypes.POINTER(wintypes.DWORD),
    ]
    _psapi.EnumProcesses.restype = wintypes.BOOL

    _WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    _user32.EnumWindows.argtypes = [_WNDENUMPROC, wintypes.LPARAM]
    _user32.EnumWindows.restype = wintypes.BOOL
    _user32.IsWindowVisible.argtypes = [wintypes.HWND]
    _user32.IsWindowVisible.restype = wintypes.BOOL
    _user32.GetWindow.argtypes = [wintypes.HWND, wintypes.UINT]
    _user32.GetWindow.restype = wintypes.HWND
    _user32.GetWindowThreadProcessId.argtypes = [
        wintypes.HWND,
        ctypes.POINTER(wintypes.DWORD),
    ]
    _user32.GetWindowThreadProcessId.restype = wintypes.DWORD
    _user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
    _user32.GetWindowTextLengthW.restype = ctypes.c_int
    _user32.SendMessageTimeoutW.argtypes = [
        wintypes.HWND,
        wintypes.UINT,
        ctypes.c_size_t,
        ctypes.c_ssize_t,
        wintypes.UINT,
        wintypes.UINT,
        ctypes.POINTER(ctypes.c_size_t),
    ]
    _user32.SendMessageTimeoutW.restype = ctypes.c_ssize_t

    def _win_handle_int(value):
        if value is None:
            return 0
        if isinstance(value, int):
            return value
        return int(getattr(value, "value", 0) or 0)

    def _win_process_cpu(pid):
        handle = _kernel32.OpenProcess(0x1000, False, pid)  # PROCESS_QUERY_LIMITED_INFORMATION
        if not handle:
            return None
        try:
            creation = wintypes.FILETIME()
            exit_time = wintypes.FILETIME()
            kernel = wintypes.FILETIME()
            user = wintypes.FILETIME()
            if not _kernel32.GetProcessTimes(
                handle,
                ctypes.byref(creation),
                ctypes.byref(exit_time),
                ctypes.byref(kernel),
                ctypes.byref(user),
            ):
                return None
            kernel_ticks = (kernel.dwHighDateTime << 32) | kernel.dwLowDateTime
            user_ticks = (user.dwHighDateTime << 32) | user.dwLowDateTime
            return (kernel_ticks + user_ticks) / 10_000_000.0
        finally:
            _kernel32.CloseHandle(handle)

    def _win_find_main_window(pid):
        found = []

        def callback(hwnd, _lparam):
            try:
                if not _user32.IsWindowVisible(hwnd):
                    return True
                if _win_handle_int(_user32.GetWindow(hwnd, 4)):  # GW_OWNER
                    return True
                window_pid = wintypes.DWORD()
                _user32.GetWindowThreadProcessId(hwnd, ctypes.byref(window_pid))
                if window_pid.value != pid:
                    return True
                has_title = _user32.GetWindowTextLengthW(hwnd) > 0
                found.append((_win_handle_int(hwnd), has_title))
            except Exception:
                pass
            return True

        callback_ref = _WNDENUMPROC(callback)
        _user32.EnumWindows(callback_ref, 0)
        if not found:
            return None
        for hwnd, has_title in found:
            if has_title:
                return hwnd
        return found[0][0]

    def _win_process_responding(pid):
        hwnd = _win_find_main_window(pid)
        if not hwnd:
            return True
        result = ctypes.c_size_t(0)
        ok = _user32.SendMessageTimeoutW(
            hwnd, 0, 0, 0, 0x0002, 500, ctypes.byref(result)
        )  # WM_NULL, SMTO_ABORTIFHUNG
        return bool(ok)

    def _win_kill_processes_in(directory_prefix):
        ids = (wintypes.DWORD * 4096)()
        needed = wintypes.DWORD(0)
        if not _psapi.EnumProcesses(ids, ctypes.sizeof(ids), ctypes.byref(needed)):
            return
        count = needed.value // ctypes.sizeof(wintypes.DWORD)
        own = os.getpid()
        prefix = os.path.normcase(directory_prefix)
        for index in range(min(count, len(ids))):
            pid = int(ids[index])
            if pid <= 0 or pid == own:
                continue
            handle = _kernel32.OpenProcess(0x1000 | 0x0001, False, pid)
            if not handle:
                continue
            try:
                buffer = ctypes.create_unicode_buffer(32768)
                size = wintypes.DWORD(len(buffer))
                if not _kernel32.QueryFullProcessImageNameW(
                    handle, 0, buffer, ctypes.byref(size)
                ):
                    continue
                if os.path.normcase(buffer.value).startswith(prefix):
                    _kernel32.TerminateProcess(handle, 1)
            finally:
                _kernel32.CloseHandle(handle)


def _unix_process_cpu(pid):
    try:
        data = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8", errors="replace")
    except OSError:
        return None
    try:
        end = data.rfind(")")
        if end < 0:
            return None
        fields = data[end + 2:].split()
        utime = int(fields[11])
        stime = int(fields[12])
        hz = os.sysconf("SC_CLK_TCK") if hasattr(os, "sysconf") else 100
        return (utime + stime) / float(hz)
    except (IndexError, ValueError, OSError):
        return None


def _unix_kill_processes_in(directory_prefix):
    import signal

    own = os.getpid()
    proc_root = Path("/proc")
    if not proc_root.is_dir():
        return
    for entry in proc_root.iterdir():
        if not entry.name.isdigit():
            continue
        pid = int(entry.name)
        if pid == own:
            continue
        try:
            exe = os.readlink(entry / "exe")
        except OSError:
            continue
        if exe.startswith(directory_prefix):
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass


def process_cpu(pid):
    if os.name == "nt":
        return _win_process_cpu(pid)
    return _unix_process_cpu(pid)


def process_responding(pid):
    if os.name == "nt":
        return _win_process_responding(pid)
    return True


def read_lines(path):
    try:
        return Path(path).read_text(encoding="utf-8", errors="replace").splitlines()
    except OSError:
        return []


def frame_time_lines(path):
    return [line for line in read_lines(path) if _FRAME_TIME.search(line)]


def frame_time_count(path):
    return len(frame_time_lines(path))


def frame_time_stats(path):
    lines = frame_time_lines(path)
    if not lines:
        return None
    match = _FRAME_STATS.search(lines[-1])
    if not match:
        return None
    return {
        "frames": int(match.group(1)),
        "median": float(match.group(2)),
        "p95": float(match.group(3)),
        "max": float(match.group(4)),
        "miss": int(match.group(5)),
    }


def problem_lines(paths):
    hits = []
    for path in paths:
        if not Path(path).exists():
            continue
        for line in read_lines(path):
            if _PROBLEM_PATTERNS.search(line):
                hits.append(line)
    return hits


def blocked_reason(paths):
    for path in paths:
        if not Path(path).exists():
            continue
        for line in read_lines(path):
            if _BLOCK_PATTERN.search(line):
                return line.strip()
    return None


def frame_time_capable(examples_dir, target):
    src = examples_dir / target
    if not src.is_dir():
        return False
    files = [path for path in src.rglob("*.odin") if path.is_file()]
    if not files:
        return False
    for path in files:
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        if _FRAMEWORK_IMPORT.search(text):
            return True
    return False


def discover_targets(examples_dir):
    exclude = {"build", "framework", "temp", "assets", "layout"}
    discovered = []
    if not examples_dir.is_dir():
        return discovered
    for entry in examples_dir.iterdir():
        if not entry.is_dir() or entry.name in exclude:
            continue
        candidates = [entry]
        try:
            candidates.extend(child for child in entry.iterdir() if child.is_dir())
        except OSError:
            pass
        for candidate in candidates:
            files = [path for path in candidate.glob("*.odin") if path.is_file()]
            if not files:
                continue
            is_runnable = False
            for path in files:
                try:
                    text = path.read_text(encoding="utf-8", errors="replace")
                except OSError:
                    continue
                if _MAIN_PATTERN.search(text):
                    is_runnable = True
                    break
            if is_runnable:
                discovered.append(candidate.relative_to(examples_dir).as_posix())
    return sorted(discovered, key=str.lower)


def artifact_name(target):
    return re.sub(r"[/\\]", "_", target)


def write_section(title):
    print()
    print(f"=== {title}")


def add_failure(message):
    FAILURES.append(message)
    print(f"  FAIL  {message}")


def add_warning(message):
    WARNINGS.append(message)
    print(f"  WARN  {message}")


def add_blocked(message):
    BLOCKED.append(message)
    print(f"  BLOCK {message}")


def format_clock(timestamp):
    return time.strftime("%H:%M:%S", time.localtime(timestamp))


def invoke_stack_dump(proc, target, cdb, log_dir):
    if not Path(cdb).exists():
        print("        (cdb not found; no stack dump)")
        return
    out = log_dir / f"{target}.stacks.txt"
    try:
        result = subprocess.run(
            [cdb, "-p", str(proc.pid), "-c", "~*k30; qd"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        content = result.stdout or ""
    except OSError as exc:
        content = str(exc)
    try:
        out.parent.mkdir(parents=True, exist_ok=True)
        out.write_text(content, encoding="utf-8")
    except OSError:
        pass
    print(f"        stacks -> {out}")
    pattern = re.compile(re.escape(target) + "!", re.IGNORECASE)
    printed = 0
    for line in content.splitlines():
        if pattern.search(line):
            print(f"          {line.strip()}")
            printed += 1
            if printed >= 14:
                break


def split_values(values):
    result = []
    for chunk in values:
        for item in str(chunk).split(","):
            item = item.strip()
            if item:
                result.append(item)
    return result


def main():
    parser = argparse.ArgumentParser(
        description="Paced verification harness for the odin-gpu examples."
    )
    parser.add_argument("--targets", action="append", default=[], metavar="NAMES",
                        help="Example names to check; comma-separated or repeated.")
    parser.add_argument("--pace-seconds", type=int, default=3)
    parser.add_argument("--pace-count", type=int, default=5)
    parser.add_argument("--warmup-seconds", type=int, default=4)
    parser.add_argument("--clean", action="store_true")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--skip-tests", action="store_true")
    parser.add_argument("--no-measure", action="store_true")
    parser.add_argument("--release", action="store_true")
    parser.add_argument("--modes", action="append", default=[], metavar="MODES",
                        help="Build modes to cover (default debug,release).")
    parser.add_argument(
        "--cdb",
        default=r"C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\cdb.exe",
    )
    args = parser.parse_args()

    # The examples framework links SDL3 at runtime. Odin ships the library with
    # the bindings, and test binaries run from a temporary directory, so the
    # directory goes on PATH.
    odin_root = ""
    try:
        root_result = subprocess.run(
            ["odin", "root"],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        odin_root = (root_result.stdout or "").strip().strip('"').rstrip("\\/")
    except OSError:
        odin_root = ""
    if odin_root:
        sdl_dir = Path(odin_root) / "vendor" / "sdl3"
        if sdl_dir.exists():
            os.environ["PATH"] = str(sdl_dir) + os.pathsep + os.environ.get("PATH", "")

    repo_root = Path(__file__).resolve().parents[2]
    examples_dir = repo_root / "examples"
    build_dir = examples_dir / "build"
    gpu_dir = repo_root / "gpu"
    log_dir = build_dir / "harness"

    # `layout` is a JS-only demo.
    exclude = {"build", "framework", "temp", "assets", "layout"}

    try:
        build_dir.mkdir(parents=True, exist_ok=True)
        log_dir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        print(f"harness: cannot create build directories: {exc}", file=sys.stderr)
        return 1

    # A leftover example window from an aborted run would hold a stale binary
    # open across the build and skew every later liveness sample.
    try:
        if os.name == "nt":
            _win_kill_processes_in(str(build_dir))
        else:
            _unix_kill_processes_in(str(build_dir))
    except Exception:
        pass

    targets = split_values(args.targets)
    if not targets:
        targets = discover_targets(examples_dir)
    if not targets:
        print(f"No runnable examples found under {examples_dir}")
        return 1

    use_measure = not args.no_measure

    modes = split_values(args.modes)
    if not modes:
        modes = ["debug", "release"]
    if args.release:
        modes = ["release"]

    exe_suffix = ".exe" if os.name == "nt" else ""
    build_script = examples_dir / "build.py"

    # -------------------------------------------------------------------------
    # 1. Build
    # -------------------------------------------------------------------------

    if not args.skip_build:
        title = (
            f"Build ({len(targets)} targets, modes: {', '.join(modes)}"
            f"{', clean' if args.clean else ''}"
            f"{', measure' if use_measure else ''})"
        )
        write_section(title)

        if args.clean:
            # Filter on the extension explicitly so only build artifacts are
            # removed; build/assets must survive.
            for path in build_dir.rglob("*"):
                try:
                    if path.is_file() and path.suffix.lower() in (".exe", ".pdb"):
                        path.unlink()
                except OSError:
                    pass

        for t in targets:
            src = examples_dir / t
            if not src.exists():
                add_failure(f"{t} : no such example directory")
                continue

            for mode in modes:
                build_args = []
                if mode.lower() == "release":
                    build_args.append("release")
                if use_measure:
                    build_args.append("measure")

                command = [sys.executable, str(build_script), t, *build_args]
                started = time.perf_counter()
                try:
                    result = subprocess.run(
                        command,
                        cwd=str(examples_dir),
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        text=True,
                        errors="replace",
                    )
                    code = result.returncode
                    out_text = result.stdout or ""
                except OSError as exc:
                    code = 1
                    out_text = str(exc)
                elapsed = time.perf_counter() - started

                if code != 0:
                    first = ""
                    for line in out_text.splitlines():
                        if "error" in line.lower():
                            first = line.strip()
                            break
                    add_failure(f"{t} [{mode}] : build exit {code}: {first}")
                    continue

                # Stage the artifact under its mode's name; a plain copy would
                # get a fresh LastWriteTime and defeat the freshness check.
                produced = build_dir / f"{artifact_name(t)}{exe_suffix}"
                staged = build_dir / f"{artifact_name(t)}.{mode}{exe_suffix}"
                try:
                    if staged.exists():
                        staged.unlink()
                    shutil.move(str(produced), str(staged))
                except OSError:
                    pass

                print(f"  ok    {t:<24} {mode:<7} {elapsed:5.1f}s")

    # -------------------------------------------------------------------------
    # 2. Freshness
    # -------------------------------------------------------------------------

    write_section("Artifact freshness")

    for t in targets:
        for mode in modes:
            exe = build_dir / f"{artifact_name(t)}.{mode}{exe_suffix}"
            if not exe.exists():
                add_failure(f"{t} [{mode}] : no executable at {exe}")
                continue

            try:
                exe_mtime = exe.stat().st_mtime
            except OSError:
                add_failure(f"{t} [{mode}] : no executable at {exe}")
                continue

            sources = []
            try:
                sources.extend(
                    path for path in gpu_dir.glob("*.odin") if path.is_file()
                )
            except OSError:
                pass
            src = examples_dir / t
            if src.exists():
                try:
                    sources.extend(
                        path for path in src.rglob("*.odin") if path.is_file()
                    )
                except OSError:
                    pass
            utils_dir = repo_root / "utils"
            try:
                sources.extend(
                    path for path in utils_dir.rglob("*.odin") if path.is_file()
                )
            except OSError:
                pass

            if not sources:
                add_warning(f"{t} [{mode}] : no sources found to compare against")
                continue

            newest = None
            newest_mtime = None
            for path in sources:
                try:
                    mtime = path.stat().st_mtime
                except OSError:
                    continue
                if newest is None or mtime > newest_mtime:
                    newest = path
                    newest_mtime = mtime
            if newest is None:
                add_warning(f"{t} [{mode}] : no sources found to compare against")
                continue

            if exe_mtime < newest_mtime:
                add_failure(
                    f"{t} [{mode}] : STALE binary {format_clock(exe_mtime)} "
                    f"older than {newest.name} at {format_clock(newest_mtime)}"
                )
            else:
                print(
                    f"  ok    {t:<24} {mode:<7} exe {format_clock(exe_mtime)} "
                    f">= src {format_clock(newest_mtime)}"
                )

    # -------------------------------------------------------------------------
    # 3. Unit tests
    # -------------------------------------------------------------------------

    if not args.skip_tests:
        write_section("Unit + Vulkan backend tests")

        # Both suites are relative package paths, so the CWD must be the
        # repository root. The readback/thread tests allocate on purpose, so
        # leak checks stay on.
        test_packages = ["tests/unit", "tests/vulkan"]
        for package in test_packages:
            for test_mode in ("debug", "-o:speed"):
                command = [
                    "odin",
                    "test",
                    package,
                    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
                ]
                if test_mode == "-o:speed":
                    command.append("-o:speed")
                try:
                    result = subprocess.run(
                        command,
                        cwd=str(repo_root),
                        stdout=subprocess.PIPE,
                        stderr=subprocess.STDOUT,
                        text=True,
                        errors="replace",
                    )
                    code = result.returncode
                    out_text = result.stdout or ""
                except OSError as exc:
                    code = 1
                    out_text = str(exc)

                summary = ""
                for line in out_text.splitlines():
                    if re.search(r"Finished .* tests", line, re.IGNORECASE):
                        summary = line
                if code == 0 and re.search(
                    r"All tests were successful", out_text, re.IGNORECASE
                ):
                    print(f"  ok    {test_mode:<8} {summary}")
                else:
                    lines = out_text.splitlines()
                    err = lines[-1] if lines else ""
                    add_failure(
                        f"{package} tests {test_mode}: exit {code}: {summary} {err}"
                    )

    # -------------------------------------------------------------------------
    # 4. Paced liveness, driven by the in-app frame-time instrument
    # -------------------------------------------------------------------------

    measure_suffix = ", frame-time driven" if use_measure else ""
    write_section(
        f"Paced liveness ({args.pace_seconds}s x {args.pace_count} + "
        f"{args.warmup_seconds}s warmup{measure_suffix})"
    )

    elapsed = args.pace_seconds * args.pace_count

    for t in targets:
        for mode in modes:
            exe = build_dir / f"{artifact_name(t)}.{mode}{exe_suffix}"
            if not exe.exists():
                print(f"  skip  {t:<24} {mode:<7} no executable")
                continue

            stdout_path = log_dir / f"{t}.{mode}.out"
            stderr_path = log_dir / f"{t}.{mode}.err"
            for log_path in (stdout_path, stderr_path):
                try:
                    log_path.unlink()
                except OSError:
                    pass
                try:
                    log_path.parent.mkdir(parents=True, exist_ok=True)
                except OSError:
                    pass

            target_measure = use_measure and frame_time_capable(examples_dir, t)

            out_f = None
            err_f = None
            proc = None
            try:
                try:
                    out_f = open(stdout_path, "wb")
                    err_f = open(stderr_path, "wb")
                    proc = subprocess.Popen(
                        [str(exe)],
                        cwd=str(build_dir),
                        stdout=out_f,
                        stderr=err_f,
                    )
                except OSError as exc:
                    add_failure(f"{t} [{mode}] : failed to start: {exc}")
                    continue

                if args.warmup_seconds > 0:
                    time.sleep(args.warmup_seconds)

                exited = False
                responding = True
                cpu_start = process_cpu(proc.pid)
                if cpu_start is None:
                    cpu_start = 0.0
                last_cpu = cpu_start
                prev_reports = frame_time_count(stdout_path)
                timeline = []
                stalls = 0

                for index in range(1, args.pace_count + 1):
                    time.sleep(args.pace_seconds)
                    if proc.poll() is not None:
                        exited = True
                        break

                    responding = process_responding(proc.pid)
                    current_cpu = process_cpu(proc.pid)
                    if current_cpu is not None:
                        last_cpu = current_cpu

                    not_responding = "" if responding else "  NOT RESPONDING"
                    if target_measure:
                        reports = frame_time_count(stdout_path)
                        delta = reports - prev_reports
                        prev_reports = reports
                        # The first tick gets a grace period: the instrument
                        # discards 30 frames and then needs 120 more before its
                        # first report.
                        if delta == 0 and index > 1:
                            stalls += 1
                        timeline.append(
                            f"    t={index * args.pace_seconds:2d}  "
                            f"reports=+{delta} cpu={last_cpu:.2f}s{not_responding}"
                        )
                    else:
                        timeline.append(
                            f"    t={index * args.pace_seconds:2d}  "
                            f"cpu={last_cpu:.2f}s{not_responding}"
                        )

                    if not responding:
                        break

                stats = frame_time_stats(stdout_path)
                block_reason = blocked_reason([stdout_path, stderr_path])

                if exited:
                    if block_reason:
                        # Not a regression: the example cannot run here at all.
                        add_blocked(f"{t} [{mode}] : {block_reason}")
                        verdict = "blocked (missing asset)"
                    else:
                        error_lines = [
                            line for line in read_lines(stderr_path) if line
                        ]
                        err = error_lines[0] if error_lines else ""
                        add_failure(f"{t} [{mode}] : exited during pacing : {err}")
                        verdict = "exited during pacing"
                elif not responding:
                    invoke_stack_dump(proc, t, args.cdb, log_dir)
                    add_failure(f"{t} [{mode}] : window stopped responding")
                    verdict = "FROZEN (window)"
                elif target_measure and stalls >= 2:
                    # One quiet tick can be a scheduling blip; sustained silence
                    # means the render loop stopped advancing while the window
                    # still pumps messages.
                    invoke_stack_dump(proc, t, args.cdb, log_dir)
                    add_failure(
                        f"{t} [{mode}] : no frame-time reports for {stalls} "
                        "consecutive samples"
                    )
                    verdict = f"STALLED ({stalls} quiet samples)"
                else:
                    current_cpu = process_cpu(proc.pid)
                    if current_cpu is not None:
                        last_cpu = current_cpu
                    rate = (
                        ((last_cpu - cpu_start) / elapsed) * 100
                        if elapsed > 0
                        else 0
                    )
                    if rate > 85:
                        add_warning(
                            f"{t} [{mode}] : responsive but pegged a core "
                            f"({rate:.0f}%)"
                        )
                    if stats:
                        verdict = (
                            f"median={stats['median']:.2f}ms "
                            f"p95={stats['p95']:.2f}ms "
                            f"max={stats['max']:.2f}ms "
                            f"miss={stats['miss']}/{stats['frames']}"
                        )
                    else:
                        if target_measure:
                            verdict = (
                                f"responsive {elapsed}s, no frame-time reports"
                            )
                            add_warning(
                                f"{t} [{mode}] : ran but emitted no frame-time "
                                "reports"
                            )
                        else:
                            verdict = (
                                f"responsive {elapsed}s "
                                "(no frame-time instrument)"
                            )

                for line in timeline:
                    print(line)
                print(f"  {t:<24} {mode:<7} {verdict}")

                if proc.poll() is None:
                    try:
                        proc.kill()
                    except OSError:
                        pass
                    try:
                        proc.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        pass
            finally:
                if proc is not None and proc.poll() is None:
                    try:
                        proc.kill()
                    except OSError:
                        pass
                    try:
                        proc.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        pass
                if out_f is not None:
                    try:
                        out_f.close()
                    except OSError:
                        pass
                if err_f is not None:
                    try:
                        err_f.close()
                    except OSError:
                        pass

            time.sleep(0.3)

            for line in problem_lines([stdout_path, stderr_path]):
                message = f"{t} [{mode}] : {line.strip()}"
                if exited and block_reason:
                    add_blocked(message)
                else:
                    add_warning(message)

    # -------------------------------------------------------------------------
    # Summary
    # -------------------------------------------------------------------------

    write_section("Summary")

    print(f"  failures: {len(FAILURES)}")
    print(f"  warnings: {len(WARNINGS)}")
    print(f"  blocked:  {len(BLOCKED)}")
    print(f"  logs:     {log_dir}")

    if BLOCKED:
        print()
        print("BLOCKED (cannot run here, not regressions):")
        for item in BLOCKED:
            print(f"  - {item}")

    if FAILURES:
        print()
        print("FAILURES:")
        for item in FAILURES:
            print(f"  - {item}")
        return 1

    print()
    print("All paced checks passed.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
