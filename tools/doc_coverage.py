#!/usr/bin/env python3
"""Reports documentation coverage for Odin declarations.

A declaration counts as documented when a `/* ... */` block or a run of `//`
lines sits directly above it (attributes such as `@(private)` may sit between
the comment and the declaration). Coverage is tracked per top-level
declaration: procedures, types, constants and variables.

By default it scans the production `gpu/` tree: `gpu/lib`, `gpu/stash`,
`testdata` and `*_test.odin` files are skipped. Pass `--all` to include them,
or give explicit files/directories as positional arguments.

Examples:
    python tools/doc_coverage.py gpu/vk_state.odin
    python tools/doc_coverage.py gpu --summary
    python tools/doc_coverage.py gpu --check
    python tools/doc_coverage.py --all --summary
"""

import argparse
import re
import sys
from dataclasses import dataclass
from pathlib import Path


# `Name :: ...` (procedure, type, constant) and `Name: Type` (global variable,
# procedure variable). Only column-zero lines are matched; fields, locals and
# enum members are indented, so they never show up here.
DECL_RE = re.compile(r"^([A-Za-z_]\w*)\s*(?:::|:)\s*")

# Top-level lines that contain `:` but are not declarations.
NON_DECL_STARTS = (
    "package ",
    "import ",
    "#",
    "@",
)


@dataclass
class Declaration:
    line: int
    name: str


@dataclass
class FileReport:
    path: Path
    declarations: list[Declaration]
    missing: list[Declaration]


def is_excluded(path: Path, root: Path) -> bool:
    try:
        rel = path.relative_to(root)
    except ValueError:
        rel = path
    parts = rel.parts
    if "lib" in parts or "stash" in parts or "testdata" in parts:
        return True
    return "_test" in path.stem


def collect_files(paths: list[Path], include_all: bool, root: Path) -> list[Path]:
    files: list[Path] = []
    for path in paths:
        if path.is_file():
            if include_all or path.suffix == ".odin":
                files.append(path)
            continue
        for file in sorted(path.rglob("*.odin")):
            if not include_all and is_excluded(file, root):
                continue
            files.append(file)
    # De-duplicate while keeping the order deterministic.
    seen: set[Path] = set()
    unique: list[Path] = []
    for file in files:
        key = file.resolve()
        if key not in seen:
            seen.add(key)
            unique.append(file)
    return unique


def block_comment_state(line: str, in_block: bool) -> bool:
    """Returns whether a `/* ... */` block is open after this line."""
    i = 0
    n = len(line)
    while i < n:
        if in_block:
            end = line.find("*/", i)
            if end < 0:
                return True
            in_block = False
            i = end + 2
            continue
        line_comment = line.find("//", i)
        block_start = line.find("/*", i)
        if block_start < 0:
            return False
        if line_comment >= 0 and line_comment < block_start:
            return False
        in_block = True
        i = block_start + 2
    return in_block


def has_doc_comment(lines: list[str], decl_index: int) -> bool:
    """True when a doc comment is attached directly above the declaration."""
    j = decl_index - 1
    # Attributes belong to the declaration; the doc sits above them.
    while j >= 0 and lines[j].lstrip().startswith("@("):
        j -= 1
    if j < 0:
        return False
    line = lines[j].strip()
    if not line:
        return False
    if line.startswith("//"):
        return True
    if line.endswith("*/"):
        # Walk back to the opening `/*` of the block.
        k = j
        while k >= 0 and "/*" not in lines[k]:
            k -= 1
        return k >= 0
    return False


def scan_file(path: Path) -> FileReport:
    text = path.read_text(encoding="utf-8", errors="replace")
    lines = text.splitlines()
    declarations: list[Declaration] = []
    missing: list[Declaration] = []
    in_block = False

    for index, raw in enumerate(lines):
        line = raw.rstrip("\r\n")
        started_in_block = in_block
        in_block = block_comment_state(line, in_block)
        if started_in_block or not line or line[0].isspace():
            continue
        if line.startswith(NON_DECL_STARTS) or line.startswith("//"):
            continue
        match = DECL_RE.match(line)
        if not match:
            continue
        name = match.group(1)
        decl = Declaration(line=index + 1, name=name)
        declarations.append(decl)
        if not has_doc_comment(lines, index):
            missing.append(decl)

    return FileReport(path=path, declarations=declarations, missing=missing)


def main() -> int:
    parser = argparse.ArgumentParser(description="Report Odin documentation coverage.")
    parser.add_argument(
        "paths",
        nargs="*",
        default=["gpu"],
        help="Files or directories to scan (default: gpu).",
    )
    parser.add_argument(
        "--all",
        action="store_true",
        help="Include gpu/lib, gpu/stash, testdata and *_test.odin files.",
    )
    parser.add_argument(
        "--summary",
        action="store_true",
        help="Print only the totals, without per-file details.",
    )
    parser.add_argument(
        "--verbose",
        action="store_true",
        help="Also list files that are fully documented.",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Exit with status 1 when any declaration is missing a doc comment.",
    )
    args = parser.parse_args()

    root = Path("gpu")
    paths = [Path(p) for p in args.paths]
    files = collect_files(paths, args.all, root)
    if not files:
        print("doc_coverage: no .odin files found", file=sys.stderr)
        return 2

    reports = [scan_file(path) for path in files]
    total = sum(len(report.declarations) for report in reports)
    documented = sum(len(report.declarations) - len(report.missing) for report in reports)
    missing = total - documented
    percent = (100.0 * documented / total) if total else 100.0

    if not args.summary:
        for report in reports:
            if not report.missing and not args.verbose:
                continue
            doc_count = len(report.declarations) - len(report.missing)
            print(f"{report.path.as_posix()}: {doc_count}/{len(report.declarations)}")
            for decl in report.missing:
                print(f"  {decl.line}: {decl.name}")

    print(
        f"doc_coverage: {documented}/{total} declarations documented "
        f"({percent:.1f}%), {missing} missing across {len(reports)} files"
    )
    return 1 if args.check and missing else 0


if __name__ == "__main__":
    sys.exit(main())
