#!/usr/bin/env python3
"""Verify the committed VMA static libraries match their target platforms.

The package ships prebuilt VMA archives so `GPU_USE_VMA` works out of the box
when the `gpu/` folder is copied into a project. This script checks that every
archive is present, has the expected object format and CPU architecture, and
exports the core VMA entry points.
"""

import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
VMA_DIR = ROOT / "gpu" / "lib" / "vma"

REQUIRED_SYMBOLS = (
    "vmaCreateAllocator",
    "vmaDestroyAllocator",
    "vmaCreateDedicatedBuffer",
    "vmaGetAllocationInfo2",
    "vmaAllocateMemory",
    "vmaGetHeapBudgets",
)

# (filename, format, machine, symbol prefix)
TARGETS = (
    ("vma_windows_x86_64.lib", "coff", 0x8664, "", ("vmaGetMemoryWin32Handle2",)),
    ("vma_windows_ARM64.lib", "coff", 0xAA64, "", ("vmaGetMemoryWin32Handle2",)),
    ("libvma_linux_x86_64.a", "elf", 62, "", ()),
    ("libvma_linux_ARM64.a", "elf", 183, "", ()),
    ("libvma_macosx_x86_64.a", "macho", 0x01000007, "_", ()),
    ("libvma_macosx_ARM64.a", "macho", 0x0100000C, "_", ()),
)


def archive_members(data):
    if not data.startswith(b"!<arch>\n"):
        raise ValueError("not an ar archive")
    pos = 8
    while pos + 60 <= len(data):
        header = data[pos : pos + 60]
        pos += 60
        if header[58:60] != b"`\n":
            raise ValueError("invalid ar member header")
        name = header[:16].decode("ascii", "replace").strip()
        size = int(header[48:58].strip() or b"0")
        member = data[pos : pos + size]
        if len(member) != size:
            raise ValueError(f"truncated ar member {name}")
        pos += size + (size & 1)
        yield name, member


def member_matches(member, fmt, machine):
    if fmt == "coff":
        return len(member) >= 20 and struct.unpack_from("<H", member, 0)[0] == machine
    if fmt == "elf":
        return (
            len(member) >= 20
            and member[:4] == b"\x7fELF"
            and struct.unpack_from("<H", member, 18)[0] == machine
        )
    if fmt == "macho":
        return (
            len(member) >= 8
            and member[:4] == b"\xcf\xfa\xed\xfe"
            and struct.unpack_from("<I", member, 4)[0] == machine
        )
    raise ValueError(f"unknown format {fmt}")


def main():
    failed = False
    for filename, fmt, machine, prefix, extra_symbols in TARGETS:
        path = VMA_DIR / filename
        if not path.is_file():
            print(f"missing {path.relative_to(ROOT)}", file=sys.stderr)
            failed = True
            continue

        data = path.read_bytes()
        try:
            members = list(archive_members(data))
            objects = [
                member
                for name, member in members
                if name not in ("/", "//", "/SYM64/", "__.SYMDEF", "__.SYMDEF SORTED")
                and member_matches(member, fmt, machine)
            ]
            if not objects:
                raise ValueError(f"no {fmt} object for machine 0x{machine:x}")

            symbols = tuple(REQUIRED_SYMBOLS) + tuple(extra_symbols)
            missing = [
                prefix + symbol for symbol in symbols if (prefix + symbol).encode() not in data
            ]
            if missing:
                raise ValueError(f"missing symbols: {', '.join(missing)}")

            print(f"ok  {filename} ({fmt} 0x{machine:x}, {len(data)} bytes)")
        except ValueError as exc:
            print(f"FAIL {filename}: {exc}", file=sys.stderr)
            failed = True

    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
