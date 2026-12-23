#!/usr/bin/env python3
"""Captures one screenshot per odin-gpu example.

Builds each target with `examples/build.py`, launches it from
`examples/build` (so relative asset paths resolve),
waits for first frames, foregrounds its window, captures the window area, and
saves a PNG.

Capture backends:
  - Windows: GDI BitBlt from the DWM-composed desktop, so Vulkan-presented
    frames are captured without external tools.
  - macOS: native `osascript` window bounds + `screencapture` (may prompt for
    Screen Recording and Accessibility permissions).
  - Linux: X11/XWayland via `xdotool` + ImageMagick `import` (or `maim`), or
    Wayland-only via `grim` with Hyprland/Sway geometry. Missing packages are
    installed through the system package manager after confirmation
    (`--install-deps` skips the prompt; `--no-install` only prints the command).

Each fresh capture is then optimized in place (`pngquant` + `optipng -o7`) when
those tools are on PATH; otherwise captures are kept unoptimized with a
warning. Only files this run captured are modified -- existing images
elsewhere are never touched.

Outputs to `examples/build/screenshots/` (ignored build output, like harness
logs) by default. A tiny PNG (< 6 KB by default) is reported as a warning:
usually a blank or clear-color-only frame.

Options:
  --targets NAMES        Example names to capture; comma-separated or repeated.
                         Defaults to every directory under examples/ declaring
                         a main procedure.
  --warmup-seconds N     Seconds to wait after launch before capturing (default 5).
  --out-dir DIR          Where to write PNGs; defaults to
                         examples/build/screenshots. Ignored with
                         --per-example-dir.
  --per-example-dir      Write each screenshot as examples/<name>/<name>.png.
  --skip-build           Reuse existing binaries instead of rebuilding.
  --min-bytes-warn N     Warn below this many bytes (default 6144).
  --install-deps         Install missing Linux packages without prompting.
  --no-install           Never install packages; print the command instead.

Example:
    examples/tools/capture_examples.py --targets minimal,triangle,cube
"""

import argparse
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import time
import zlib
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


class CaptureError(Exception):
    pass


def _stop_process(proc):
    if proc.poll() is None:
        try:
            proc.kill()
        except OSError:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            pass


def _png_dimensions(path):
    try:
        data = Path(path).read_bytes()[:24]
    except OSError:
        return None
    if len(data) >= 24 and data[:8] == b"\x89PNG\r\n\x1a\n":
        return struct.unpack(">II", data[16:24])
    return None


def _write_png(path, width, height, raw_rows):
    def chunk(tag, data):
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    payload = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", ihdr)
        + chunk(b"IDAT", zlib.compress(raw_rows, 6))
        + chunk(b"IEND", b"")
    )
    Path(path).write_bytes(payload)


_opt_tools_warned = False


def optimize_capture(path):
    global _opt_tools_warned
    path = Path(path)
    pngquant = shutil.which("pngquant")
    optipng = shutil.which("optipng")
    if not pngquant or not optipng:
        if not _opt_tools_warned:
            _opt_tools_warned = True
            print("  WARN  pngquant/optipng not on PATH; keeping unoptimized captures")
        return
    devnull = subprocess.DEVNULL
    result = subprocess.run(
        [pngquant, "--quality=65-80", "--force", str(path), "-o", str(path)],
        stdout=devnull,
        stderr=devnull,
    )
    if result.returncode != 0:
        # Some files reject quality bounds; retry unbounded before giving up.
        result = subprocess.run(
            [pngquant, "--force", str(path), "-o", str(path)],
            stdout=devnull,
            stderr=devnull,
        )
        if result.returncode != 0:
            print(f"  WARN  {path.name} : pngquant failed, keeping unoptimized")
            return
    result = subprocess.run(
        [optipng, "-o7", "-quiet", str(path)],
        stdout=devnull,
        stderr=devnull,
    )
    if result.returncode != 0:
        print(f"  WARN  {path.name} : optipng failed, keeping pngquant output")


if os.name == "nt":
    import ctypes
    from ctypes import wintypes

    _user32 = ctypes.WinDLL("user32", use_last_error=True)
    _gdi32 = ctypes.WinDLL("gdi32", use_last_error=True)
    _kernel32 = ctypes.WinDLL("kernel32", use_last_error=True)

    class _RECT(ctypes.Structure):
        _fields_ = [
            ("left", ctypes.c_long),
            ("top", ctypes.c_long),
            ("right", ctypes.c_long),
            ("bottom", ctypes.c_long),
        ]

    class _POINT(ctypes.Structure):
        _fields_ = [("x", ctypes.c_long), ("y", ctypes.c_long)]

    class _BITMAPINFOHEADER(ctypes.Structure):
        _fields_ = [
            ("biSize", wintypes.DWORD),
            ("biWidth", wintypes.LONG),
            ("biHeight", wintypes.LONG),
            ("biPlanes", wintypes.WORD),
            ("biBitCount", wintypes.WORD),
            ("biCompression", wintypes.DWORD),
            ("biSizeImage", wintypes.DWORD),
            ("biXPelsPerMeter", wintypes.LONG),
            ("biYPelsPerMeter", wintypes.LONG),
            ("biClrUsed", wintypes.DWORD),
            ("biClrImportant", wintypes.DWORD),
        ]

    class _BITMAPINFO(ctypes.Structure):
        _fields_ = [
            ("bmiHeader", _BITMAPINFOHEADER),
            ("bmiColors", wintypes.DWORD * 3),
        ]

    _WNDENUMPROC = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)

    _user32.IsWindowVisible.argtypes = [wintypes.HWND]
    _user32.IsWindowVisible.restype = wintypes.BOOL
    _user32.GetWindow.argtypes = [wintypes.HWND, wintypes.UINT]
    _user32.GetWindow.restype = wintypes.HWND
    _user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    _user32.GetWindowThreadProcessId.restype = wintypes.DWORD
    _user32.GetWindowTextLengthW.argtypes = [wintypes.HWND]
    _user32.GetWindowTextLengthW.restype = ctypes.c_int
    _user32.EnumWindows.argtypes = [_WNDENUMPROC, wintypes.LPARAM]
    _user32.EnumWindows.restype = wintypes.BOOL
    _user32.SetForegroundWindow.argtypes = [wintypes.HWND]
    _user32.SetForegroundWindow.restype = wintypes.BOOL
    _user32.GetForegroundWindow.argtypes = []
    _user32.GetForegroundWindow.restype = wintypes.HWND
    _user32.BringWindowToTop.argtypes = [wintypes.HWND]
    _user32.BringWindowToTop.restype = wintypes.BOOL
    _user32.ShowWindow.argtypes = [wintypes.HWND, ctypes.c_int]
    _user32.ShowWindow.restype = wintypes.BOOL
    _user32.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD, wintypes.BOOL]
    _user32.AttachThreadInput.restype = wintypes.BOOL
    _kernel32.GetCurrentThreadId.argtypes = []
    _kernel32.GetCurrentThreadId.restype = wintypes.DWORD
    _user32.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(_RECT)]
    _user32.GetClientRect.restype = wintypes.BOOL
    _user32.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(_RECT)]
    _user32.GetWindowRect.restype = wintypes.BOOL
    _user32.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(_POINT)]
    _user32.ClientToScreen.restype = wintypes.BOOL
    _user32.GetDC.argtypes = [wintypes.HWND]
    _user32.GetDC.restype = ctypes.c_void_p
    _user32.ReleaseDC.argtypes = [wintypes.HWND, ctypes.c_void_p]
    _user32.ReleaseDC.restype = ctypes.c_int
    _gdi32.CreateCompatibleDC.argtypes = [ctypes.c_void_p]
    _gdi32.CreateCompatibleDC.restype = ctypes.c_void_p
    _gdi32.CreateCompatibleBitmap.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int]
    _gdi32.CreateCompatibleBitmap.restype = ctypes.c_void_p
    _gdi32.SelectObject.argtypes = [ctypes.c_void_p, ctypes.c_void_p]
    _gdi32.SelectObject.restype = ctypes.c_void_p
    _gdi32.BitBlt.argtypes = [
        ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int,
        ctypes.c_void_p, ctypes.c_int, ctypes.c_int, wintypes.DWORD,
    ]
    _gdi32.BitBlt.restype = wintypes.BOOL
    _gdi32.GetDIBits.argtypes = [
        ctypes.c_void_p, ctypes.c_void_p, wintypes.UINT, wintypes.UINT,
        ctypes.c_void_p, ctypes.POINTER(_BITMAPINFO), wintypes.UINT,
    ]
    _gdi32.GetDIBits.restype = ctypes.c_int
    _gdi32.DeleteObject.argtypes = [ctypes.c_void_p]
    _gdi32.DeleteObject.restype = wintypes.BOOL
    _gdi32.DeleteDC.argtypes = [ctypes.c_void_p]
    _gdi32.DeleteDC.restype = wintypes.BOOL

    def _handle_int(value):
        if value is None:
            return 0
        if isinstance(value, int):
            return value
        return int(getattr(value, "value", 0) or 0)

    def _win_main_window(pid):
        found = []

        def callback(hwnd, _lparam):
            try:
                if not _user32.IsWindowVisible(hwnd):
                    return True
                if _handle_int(_user32.GetWindow(hwnd, 4)):
                    return True
                window_pid = wintypes.DWORD()
                _user32.GetWindowThreadProcessId(hwnd, ctypes.byref(window_pid))
                if window_pid.value != pid:
                    return True
                hwnd_value = _handle_int(hwnd)
                has_title = _user32.GetWindowTextLengthW(hwnd) > 0
                found.append((hwnd_value, has_title))
            except Exception:
                pass
            return True

        callback_ref = _WNDENUMPROC(callback)
        _user32.EnumWindows(callback_ref, 0)
        if not found:
            return None
        for hwnd_value, has_title in found:
            if has_title:
                return hwnd_value
        return found[0][0]

    def _win_activate_window(hwnd):
        foreground = _user32.GetForegroundWindow()
        current_thread = _kernel32.GetCurrentThreadId()
        foreground_thread = 0
        if foreground:
            foreground_thread = _user32.GetWindowThreadProcessId(foreground, None)
        target_thread = _user32.GetWindowThreadProcessId(hwnd, None)
        attached_foreground = False
        attached_target = False
        try:
            if foreground_thread and foreground_thread != current_thread:
                attached_foreground = bool(
                    _user32.AttachThreadInput(current_thread, foreground_thread, True)
                )
            if target_thread and target_thread != current_thread:
                attached_target = bool(
                    _user32.AttachThreadInput(current_thread, target_thread, True)
                )
            _user32.ShowWindow(hwnd, 9)  # SW_RESTORE
            _user32.BringWindowToTop(hwnd)
            _user32.SetForegroundWindow(hwnd)
        finally:
            if attached_target:
                _user32.AttachThreadInput(current_thread, target_thread, False)
            if attached_foreground:
                _user32.AttachThreadInput(current_thread, foreground_thread, False)

    def _win_capture_region(x, y, width, height, path):
        screen_dc = _user32.GetDC(None)
        if not screen_dc:
            raise CaptureError("GetDC failed")
        mem_dc = None
        bitmap = None
        try:
            mem_dc = _gdi32.CreateCompatibleDC(screen_dc)
            bitmap = _gdi32.CreateCompatibleBitmap(screen_dc, width, height)
            if not mem_dc or not bitmap:
                raise CaptureError("GDI allocation failed")
            old = _gdi32.SelectObject(mem_dc, bitmap)
            try:
                blt_ok = _gdi32.BitBlt(
                    mem_dc, 0, 0, width, height, screen_dc, x, y,
                    0x00CC0020 | 0x40000000,
                )
            finally:
                if old:
                    _gdi32.SelectObject(mem_dc, old)
            if not blt_ok:
                raise CaptureError("BitBlt failed")
            info = _BITMAPINFO()
            info.bmiHeader.biSize = ctypes.sizeof(_BITMAPINFOHEADER)
            info.bmiHeader.biWidth = width
            info.bmiHeader.biHeight = -height  # top-down DIB
            info.bmiHeader.biPlanes = 1
            info.bmiHeader.biBitCount = 32
            info.bmiHeader.biCompression = 0  # BI_RGB
            buffer = (ctypes.c_ubyte * (width * height * 4))()
            lines = _gdi32.GetDIBits(
                mem_dc, bitmap, 0, height,
                ctypes.cast(buffer, ctypes.c_void_p), ctypes.byref(info), 0,
            )
            if lines == 0:
                raise CaptureError("GetDIBits failed")
        finally:
            if mem_dc:
                _gdi32.DeleteDC(mem_dc)
            if bitmap:
                _gdi32.DeleteObject(bitmap)
            _user32.ReleaseDC(None, screen_dc)

        raw = bytes(buffer)
        stride = width * 4
        rows = bytearray()
        for row in range(height):
            source = raw[row * stride:(row + 1) * stride]
            rgb = bytearray(width * 3)
            rgb[0::3] = source[2::4]  # B -> R
            rgb[1::3] = source[1::4]  # G
            rgb[2::3] = source[0::4]  # R -> B
            rows.append(0)
            rows.extend(rgb)
        _write_png(path, width, height, bytes(rows))

    class WindowsBackend:
        def prepare(self, args):
            pass

        def env(self):
            return {}

        def find_window(self, proc):
            deadline = time.monotonic() + 15
            while time.monotonic() < deadline:
                if proc.poll() is not None:
                    return None
                hwnd = _win_main_window(proc.pid)
                if hwnd:
                    return hwnd
                time.sleep(0.3)
            return None

        def focus_and_bounds(self, proc, hwnd):
            _win_activate_window(hwnd)
            time.sleep(0.5)
            rect = _RECT()
            point = _POINT(0, 0)
            x = y = width = height = 0
            if (
                _user32.GetClientRect(hwnd, ctypes.byref(rect))
                and _user32.ClientToScreen(hwnd, ctypes.byref(point))
            ):
                x = point.x
                y = point.y
                width = rect.right - rect.left
                height = rect.bottom - rect.top
            if width <= 0 or height <= 0:
                rect = _RECT()
                if not _user32.GetWindowRect(hwnd, ctypes.byref(rect)):
                    raise CaptureError("GetWindowRect failed")
                x = rect.left
                y = rect.top
                width = rect.right - rect.left
                height = rect.bottom - rect.top
            if width <= 0 or height <= 0:
                raise CaptureError(f"window has no area ({width}x{height})")
            return x, y, width, height

        def capture(self, proc, handle, bounds, png):
            _win_capture_region(*bounds, png)


_LINUX_PACKAGES = {
    "apt-get": {"xdotool": "xdotool", "imagemagick": "imagemagick", "grim": "grim", "maim": "maim"},
    "dnf": {"xdotool": "xdotool", "imagemagick": "ImageMagick", "grim": "grim", "maim": "maim"},
    "pacman": {"xdotool": "xdotool", "imagemagick": "imagemagick", "grim": "grim", "maim": "maim"},
    "zypper": {"xdotool": "xdotool", "imagemagick": "ImageMagick", "grim": "grim", "maim": "maim"},
    "apk": {"xdotool": "xdotool", "imagemagick": "imagemagick", "grim": "grim", "maim": "maim"},
}


def _detect_package_manager():
    for name in ("apt-get", "dnf", "pacman", "zypper", "apk"):
        if shutil.which(name):
            return name
    return None


def _linux_install_commands(manager, package_names, prefix):
    if manager == "apt-get":
        return [
            [*prefix, "apt-get", "update"],
            [*prefix, "apt-get", "install", "-y", *package_names],
        ]
    if manager == "dnf":
        return [[*prefix, "dnf", "install", "-y", *package_names]]
    if manager == "pacman":
        return [[*prefix, "pacman", "-S", "--needed", "--noconfirm", *package_names]]
    if manager == "zypper":
        return [[*prefix, "zypper", "--non-interactive", "install", *package_names]]
    if manager == "apk":
        return [[*prefix, "apk", "add", *package_names]]
    return []


def _ensure_linux_packages(packages, args):
    missing_desc = ", ".join(packages)
    manager = _detect_package_manager()
    if manager is None:
        raise CaptureError(
            f"missing Linux capture dependencies ({missing_desc}); "
            "no supported package manager found, install them manually"
        )
    mapping = _LINUX_PACKAGES[manager]
    package_names = [mapping[name] for name in packages]

    is_root = hasattr(os, "geteuid") and os.geteuid() == 0
    if is_root:
        prefix = []
        have_privilege = True
    elif shutil.which("sudo"):
        prefix = ["sudo"]
        have_privilege = True
    elif shutil.which("pkexec"):
        prefix = ["pkexec"]
        have_privilege = True
    else:
        prefix = []
        have_privilege = False

    manual_prefix = ["sudo"] if not is_root else []
    manual_commands = _linux_install_commands(manager, package_names, manual_prefix)
    manual = " && ".join(" ".join(command) for command in manual_commands)

    if not have_privilege:
        raise CaptureError(
            f"missing Linux capture dependencies ({missing_desc}); install with: {manual}"
        )
    if args.no_install:
        raise CaptureError(
            f"missing Linux capture dependencies ({missing_desc}); install with: {manual}"
        )
    if not args.install_deps:
        if not sys.stdin.isatty():
            raise CaptureError(
                f"missing Linux capture dependencies ({missing_desc}); non-interactive session; "
                f"pass --install-deps to install with: {manual}"
            )
        print(f"Missing Linux capture dependencies: {missing_desc}")
        print(f"Install command: {manual}")
        try:
            answer = input("Install now? [y/N] ").strip().lower()
        except (EOFError, KeyboardInterrupt):
            answer = ""
        if answer not in ("y", "yes"):
            raise CaptureError(
                f"missing Linux capture dependencies ({missing_desc}); install with: {manual}"
            )

    install_commands = _linux_install_commands(manager, package_names, prefix)
    print(f"Installing packages: {', '.join(package_names)}")
    for command in install_commands:
        print("  " + " ".join(command))
        try:
            result = subprocess.run(command)
        except OSError as exc:
            raise CaptureError(f"package installation failed ({exc}); install manually: {manual}")
        if result.returncode != 0:
            raise CaptureError(
                f"package installation failed (exit {result.returncode}); install manually: {manual}"
            )


def _xdotool_geometry(window_id):
    try:
        result = subprocess.run(
            ["xdotool", "getwindowgeometry", "--shell", str(window_id)],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            errors="replace",
        )
    except OSError:
        return None
    if result.returncode != 0:
        return None
    values = {}
    for line in result.stdout.splitlines():
        if "=" in line:
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip()
    try:
        return int(values["X"]), int(values["Y"]), int(values["WIDTH"]), int(values["HEIGHT"])
    except (KeyError, ValueError):
        return None


def _hyprland_clients():
    try:
        result = subprocess.run(
            ["hyprctl", "clients", "-j"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
    except OSError as exc:
        raise CaptureError(str(exc))
    if result.returncode != 0:
        raise CaptureError((result.stderr or "").strip() or "hyprctl clients failed")
    try:
        return json.loads(result.stdout)
    except json.JSONDecodeError as exc:
        raise CaptureError(f"hyprctl clients returned invalid JSON: {exc}")


def _sway_find_window(node, pid):
    if not isinstance(node, dict):
        return None
    for key in ("nodes", "floating_nodes"):
        for child in node.get(key) or []:
            if not isinstance(child, dict):
                continue
            if child.get("pid") == pid and child.get("type") in ("con", "floating_con"):
                rect = child.get("rect") or {}
                if int(rect.get("width", 0) or 0) > 0 and int(rect.get("height", 0) or 0) > 0:
                    return child
            found = _sway_find_window(child, pid)
            if found:
                return found
    return None


def _sway_find_node_by_id(node, node_id):
    if not isinstance(node, dict):
        return None
    if node.get("id") == node_id:
        return node
    for key in ("nodes", "floating_nodes"):
        for child in node.get(key) or []:
            found = _sway_find_node_by_id(child, node_id)
            if found:
                return found
    return None


class LinuxBackend:
    def __init__(self):
        if os.environ.get("DISPLAY"):
            self.mode = "x11"
        elif os.environ.get("HYPRLAND_INSTANCE_SIGNATURE") or shutil.which("hyprctl"):
            self.mode = "hyprland"
        elif os.environ.get("SWAYSOCK") or shutil.which("swaymsg"):
            self.mode = "sway"
        else:
            raise CaptureError(
                "Wayland session without X11/XWayland and no supported window-query tool "
                "(Hyprland or Sway)"
            )

    def env(self):
        if self.mode == "x11":
            return {"SDL_VIDEODRIVER": "x11"}
        return {}

    def prepare(self, args):
        if self.mode == "x11":
            missing = []
            if not shutil.which("xdotool"):
                missing.append("xdotool")
            if not (shutil.which("import") or shutil.which("magick") or shutil.which("maim")):
                missing.append("imagemagick")
            if missing:
                _ensure_linux_packages(missing, args)
            if not shutil.which("xdotool"):
                raise CaptureError("missing required tool: xdotool")
            if not (shutil.which("import") or shutil.which("magick") or shutil.which("maim")):
                raise CaptureError("missing required screenshot tool (import, magick or maim)")
        else:
            if not shutil.which("grim"):
                _ensure_linux_packages(["grim"], args)
            if not shutil.which("grim"):
                raise CaptureError("missing required tool: grim")
            if self.mode == "hyprland" and not shutil.which("hyprctl"):
                raise CaptureError("hyprctl not found (is Hyprland running in this session?)")
            if self.mode == "sway" and not shutil.which("swaymsg"):
                raise CaptureError("swaymsg not found (is Sway running in this session?)")

    def find_window(self, proc):
        deadline = time.monotonic() + 15
        last_error = None
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                return None
            try:
                if self.mode == "x11":
                    result = subprocess.run(
                        ["xdotool", "search", "--onlyvisible", "--pid", str(proc.pid)],
                        stdout=subprocess.PIPE,
                        stderr=subprocess.DEVNULL,
                        text=True,
                        errors="replace",
                    )
                    ids = [line.strip() for line in result.stdout.splitlines() if line.strip().isdigit()]
                    if ids:
                        best = None
                        for wid in ids:
                            geom = _xdotool_geometry(wid)
                            if geom is None:
                                return wid
                            if geom[2] > 0 and geom[3] > 0:
                                area = geom[2] * geom[3]
                                if best is None or area > best[1]:
                                    best = (wid, area)
                        if best:
                            return best[0]
                elif self.mode == "hyprland":
                    clients = _hyprland_clients()
                    candidates = [c for c in clients if c.get("pid") == proc.pid]
                    mapped = [c for c in candidates if c.get("mapped", True)]
                    for client in mapped or candidates:
                        size = client.get("size") or [0, 0]
                        if len(size) >= 2 and int(size[0]) > 0 and int(size[1]) > 0:
                            return client.get("address")
                else:
                    result = subprocess.run(
                        ["swaymsg", "-t", "get_tree", "-r"],
                        stdout=subprocess.PIPE,
                        stderr=subprocess.PIPE,
                        text=True,
                        errors="replace",
                    )
                    if result.returncode != 0:
                        last_error = CaptureError((result.stderr or "").strip() or "swaymsg get_tree failed")
                    else:
                        try:
                            tree = json.loads(result.stdout)
                        except json.JSONDecodeError as exc:
                            last_error = CaptureError(f"invalid sway tree JSON: {exc}")
                        else:
                            node = _sway_find_window(tree, proc.pid)
                            if node:
                                return node.get("id")
            except CaptureError as exc:
                last_error = exc
            time.sleep(0.3)
        if last_error is not None:
            raise last_error
        return None

    def focus_and_bounds(self, proc, handle):
        devnull = subprocess.DEVNULL
        if self.mode == "x11":
            for command in (
                ["xdotool", "windowactivate", str(handle)],
                ["xdotool", "windowfocus", str(handle)],
            ):
                try:
                    if subprocess.run(command, stdout=devnull, stderr=devnull).returncode == 0:
                        break
                except OSError:
                    pass
            time.sleep(0.5)
            geom = _xdotool_geometry(handle)
            if geom is None:
                raise CaptureError("xdotool getwindowgeometry failed")
            x, y, width, height = geom
        elif self.mode == "hyprland":
            try:
                subprocess.run(
                    ["hyprctl", "dispatch", "focuswindow", f"address:{handle}"],
                    stdout=devnull,
                    stderr=devnull,
                )
            except OSError:
                pass
            time.sleep(0.5)
            clients = _hyprland_clients()
            client = None
            for candidate in clients:
                if candidate.get("address") == handle:
                    client = candidate
                    break
            if client is None:
                for candidate in clients:
                    if candidate.get("pid") == proc.pid:
                        client = candidate
                        break
            if client is None:
                raise CaptureError("window disappeared before capture")
            at = client.get("at") or [0, 0]
            size = client.get("size") or [0, 0]
            x, y = int(at[0]), int(at[1])
            width, height = int(size[0]), int(size[1])
        else:
            try:
                subprocess.run(
                    ["swaymsg", f"[con_id={handle}] focus"],
                    stdout=devnull,
                    stderr=devnull,
                )
            except OSError:
                pass
            time.sleep(0.5)
            try:
                result = subprocess.run(
                    ["swaymsg", "-t", "get_tree", "-r"],
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    text=True,
                    errors="replace",
                )
            except OSError as exc:
                raise CaptureError(str(exc))
            if result.returncode != 0:
                raise CaptureError((result.stderr or "").strip() or "swaymsg get_tree failed")
            try:
                tree = json.loads(result.stdout)
            except json.JSONDecodeError as exc:
                raise CaptureError(f"invalid sway tree JSON: {exc}")
            node = _sway_find_node_by_id(tree, handle)
            if node is None:
                node = _sway_find_window(tree, proc.pid)
            if node is None:
                raise CaptureError("window disappeared before capture")
            rect = node.get("rect") or {}
            x = int(rect.get("x", 0))
            y = int(rect.get("y", 0))
            width = int(rect.get("width", 0))
            height = int(rect.get("height", 0))
        if width <= 0 or height <= 0:
            raise CaptureError(f"window has no area ({width}x{height})")
        return x, y, width, height

    def capture(self, proc, handle, bounds, png):
        devnull = subprocess.DEVNULL
        if self.mode == "x11":
            x, y, width, height = bounds
            import_tool = shutil.which("import")
            magick_tool = shutil.which("magick")
            maim_tool = shutil.which("maim")
            if import_tool or magick_tool:
                base = [import_tool] if import_tool else [magick_tool, "import"]
                attempts = [
                    [*base, "-window", str(handle), str(png)],
                    [*base, "-window", "root", "-crop", f"{width}x{height}+{x}+{y}", "+repage", str(png)],
                ]
            elif maim_tool:
                attempts = [
                    [maim_tool, "-i", str(handle), str(png)],
                    [maim_tool, "-g", f"{width}x{height}+{x}+{y}", str(png)],
                ]
            else:
                raise CaptureError("missing screenshot tool (import, magick or maim)")
            last_error = None
            for command in attempts:
                try:
                    result = subprocess.run(
                        command,
                        stdout=devnull,
                        stderr=subprocess.PIPE,
                        text=True,
                        errors="replace",
                    )
                except OSError as exc:
                    last_error = str(exc)
                    continue
                output = Path(png)
                if result.returncode == 0 and output.exists() and output.stat().st_size > 0:
                    return
                last_error = (result.stderr or "").strip() or f"{command[0]} exited with code {result.returncode}"
            raise CaptureError(last_error or "screenshot failed")

        x, y, width, height = bounds
        grim = shutil.which("grim") or "grim"
        command = [grim, "-g", f"{x},{y} {width}x{height}", str(png)]
        try:
            result = subprocess.run(
                command,
                stdout=devnull,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
        except OSError as exc:
            raise CaptureError(str(exc))
        if result.returncode != 0:
            raise CaptureError((result.stderr or "").strip() or "grim failed")
        output = Path(png)
        if not output.exists() or output.stat().st_size == 0:
            raise CaptureError("grim produced no file")


class MacBackend:
    def __init__(self):
        self.osascript = shutil.which("osascript")
        if not self.osascript and Path("/usr/bin/osascript").exists():
            self.osascript = "/usr/bin/osascript"
        self.screencapture = shutil.which("screencapture")
        if not self.screencapture and Path("/usr/sbin/screencapture").exists():
            self.screencapture = "/usr/sbin/screencapture"

    def prepare(self, args):
        if not self.osascript:
            raise CaptureError("osascript not found")
        if not self.screencapture:
            raise CaptureError("screencapture not found")

    def env(self):
        return {}

    def _frontmost(self, pid):
        script = (
            'tell application "System Events"\n'
            f'    set targetProc to first process whose unix id is {pid}\n'
            '    set frontmost of targetProc to true\n'
            'end tell'
        )
        result = subprocess.run(
            [self.osascript, "-e", script],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
        if result.returncode != 0:
            raise CaptureError((result.stderr or "").strip() or "osascript failed")

    def _bounds(self, pid):
        script = (
            'tell application "System Events"\n'
            f'    set targetProc to first process whose unix id is {pid}\n'
            '    set targetWindow to window 1 of targetProc\n'
            '    set windowPos to position of targetWindow\n'
            '    set windowSize to size of targetWindow\n'
            '    return (item 1 of windowPos as text) & "," & (item 2 of windowPos as text) & "," & (item 1 of windowSize as text) & "," & (item 2 of windowSize as text)\n'
            'end tell'
        )
        result = subprocess.run(
            [self.osascript, "-e", script],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
        if result.returncode != 0:
            raise CaptureError((result.stderr or "").strip() or "osascript failed")
        numbers = re.findall(r"-?\d+", result.stdout)
        if len(numbers) < 4:
            raise CaptureError("could not read window bounds")
        return tuple(int(value) for value in numbers[:4])

    def find_window(self, proc):
        deadline = time.monotonic() + 15
        last_error = None
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                return None
            try:
                self._bounds(proc.pid)
                return True
            except CaptureError as exc:
                text = str(exc).lower()
                if "assistive" in text or "not allowed" in text or "not permitted" in text:
                    raise CaptureError(f"System Events permission required: {exc}")
                last_error = exc
            time.sleep(0.3)
        if last_error is not None and "permission" in str(last_error).lower():
            raise last_error
        return None

    def focus_and_bounds(self, proc, _handle):
        self._frontmost(proc.pid)
        time.sleep(0.5)
        x, y, width, height = self._bounds(proc.pid)
        if width <= 0 or height <= 0:
            raise CaptureError(f"window has no area ({width}x{height})")
        return x, y, width, height

    def capture(self, proc, _handle, bounds, png):
        x, y, width, height = bounds
        result = subprocess.run(
            [self.screencapture, "-x", "-R", f"{x},{y},{width},{height}", str(png)],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            errors="replace",
        )
        output = Path(png)
        if result.returncode != 0 or not output.exists():
            raise CaptureError((result.stderr or result.stdout or "screencapture failed").strip())
        if output.stat().st_size == 0:
            raise CaptureError("screencapture produced an empty file")


def _collect_targets(examples_dir, target_args):
    exclude = {"build", "framework", "temp", "assets", "layout", "surface_stress", "screenshots"}
    targets = []
    for chunk in target_args:
        for name in chunk.split(","):
            name = name.strip()
            if name:
                targets.append(name)
    if targets:
        return targets
    if not examples_dir.is_dir():
        return []
    for entry in sorted(examples_dir.iterdir(), key=lambda p: p.name):
        if not entry.is_dir() or entry.name in exclude:
            continue
        is_runnable = False
        for odin_file in entry.glob("*.odin"):
            if not odin_file.is_file():
                continue
            try:
                text = odin_file.read_text(errors="replace")
            except OSError:
                continue
            if re.search(r"^main\s*::", text, re.MULTILINE | re.IGNORECASE):
                is_runnable = True
                break
        if is_runnable:
            targets.append(entry.name)
    return targets


def main():
    parser = argparse.ArgumentParser(description="Capture one screenshot per odin-gpu example.")
    parser.add_argument("--targets", action="append", default=[], metavar="NAMES",
                        help="Comma-separated example names or repeated flag; defaults to runnable examples.")
    parser.add_argument("--warmup-seconds", type=int, default=5)
    parser.add_argument("--out-dir", default="")
    parser.add_argument("--skip-build", action="store_true")
    parser.add_argument("--per-example-dir", action="store_true")
    parser.add_argument("--min-bytes-warn", type=int, default=6144)
    parser.add_argument("--install-deps", action="store_true",
                        help="Install missing Linux packages without prompting.")
    parser.add_argument("--no-install", action="store_true",
                        help="Never install packages; print the command instead.")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parents[2]
    examples_dir = repo_root / "examples"
    build_dir = examples_dir / "build"
    out_dir = Path(args.out_dir) if args.out_dir else build_dir / "screenshots"
    out_dir.mkdir(parents=True, exist_ok=True)

    try:
        if os.name == "nt":
            backend = WindowsBackend()
        elif sys.platform == "darwin":
            backend = MacBackend()
        else:
            backend = LinuxBackend()
        backend.prepare(args)
    except CaptureError as exc:
        print(f"capture_examples: {exc}", file=sys.stderr)
        return 1

    targets = _collect_targets(examples_dir, args.targets)
    if not targets:
        print(f"No runnable examples found under {examples_dir}")
        return 1

    failures = []
    warnings = []

    for target in targets:
        exe = build_dir / (f"{target}.exe" if os.name == "nt" else target)

        if not args.skip_build:
            src = examples_dir / target
            if not src.exists():
                failures.append(f"{target} : no such example directory")
                print(f"  FAIL  {target} : no such example directory")
                continue
            build_command = [sys.executable, str(examples_dir / "build.py"), target]
            try:
                build = subprocess.run(
                    build_command,
                    cwd=str(examples_dir),
                    stdout=subprocess.PIPE,
                    stderr=subprocess.STDOUT,
                    text=True,
                    errors="replace",
                )
                build_code = build.returncode
            except OSError as exc:
                print(f"  FAIL  {target} : build failed ({exc})")
                failures.append(f"{target} : build failed ({exc})")
                continue
            if build_code != 0 or not exe.exists():
                failures.append(f"{target} : build failed (exit {build_code})")
                print(f"  FAIL  {target} : build failed (exit {build_code})")
                continue
        elif not exe.exists():
            failures.append(f"{target} : no executable at {exe} (use without --skip-build first)")
            print(f"  FAIL  {target} : no executable")
            continue

        env = os.environ.copy()
        env.update(backend.env())
        try:
            proc = subprocess.Popen(
                [str(exe)],
                cwd=str(build_dir),
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
        except OSError as exc:
            failures.append(f"{target} : failed to start: {exc}")
            print(f"  FAIL  {target} : failed to start")
            continue

        try:
            time.sleep(args.warmup_seconds)
            if proc.poll() is not None:
                failures.append(f"{target} : exited during warmup (exit {proc.returncode})")
                print(f"  FAIL  {target} : exited during warmup")
                continue

            try:
                handle = backend.find_window(proc)
            except CaptureError as exc:
                failures.append(f"{target} : {exc}")
                print(f"  FAIL  {target} : {exc}")
                continue
            if handle is None:
                failures.append(f"{target} : no window handle appeared")
                print(f"  FAIL  {target} : no window handle")
                continue

            try:
                bounds = backend.focus_and_bounds(proc, handle)
            except CaptureError as exc:
                message = str(exc)
                failures.append(f"{target} : {message}")
                if message.startswith("window has no area"):
                    print(f"  FAIL  {target} : window has no area")
                else:
                    print(f"  FAIL  {target} : {message}")
                continue

            x, y, width, height = bounds
            if width <= 0 or height <= 0:
                failures.append(f"{target} : window has no area ({width}x{height})")
                print(f"  FAIL  {target} : window has no area")
                continue

            png = (
                examples_dir / target / f"{target}.png"
                if args.per_example_dir
                else out_dir / f"{target}.png"
            )
            try:
                backend.capture(proc, handle, bounds, png)
            except Exception as exc:
                failures.append(f"{target} : capture failed : {exc}")
                print(f"  FAIL  {target} : capture failed")
                continue

            _stop_process(proc)
            time.sleep(0.3)
            optimize_capture(png)

            size = png.stat().st_size
            dims = _png_dimensions(png)
            if dims:
                width, height = dims
            if size < args.min_bytes_warn:
                warnings.append(f"{target} : {png} is only {size} bytes (possibly blank)")
                print(f"  WARN  {target:<24} {png} ({size} bytes, possibly blank)")
            else:
                print(f"  ok    {target:<24} {png} ({size} bytes, {width}x{height})")
        finally:
            _stop_process(proc)

    print("")
    print(
        f"  captured: {len(targets) - len(failures)}  failures: {len(failures)}  "
        f"warnings: {len(warnings)}  out: {out_dir}"
    )
    if failures:
        print("")
        print("FAILURES:")
        for failure in failures:
            print(f"  - {failure}")
        return 1
    print("Capture pass complete.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
