#!/usr/bin/env python3
"""Formats the Odin files that are not committed yet.

Scope is the work in progress: only files with uncommitted changes or new files
are passed to odinfmt, with the root odinfmt.json. Committed files are left alone
so a formatting pass cannot churn the tree.

    tools/format.py          format changed files, list what was rewritten
    tools/format.py --check  same, but exit 1 if anything had to be rewritten

`--check` formats as it checks: after a failure the tree is already clean, so a
hook can fail the commit and leave nothing to redo but the staging.
"""

import argparse
import hashlib
import subprocess
import sys
from pathlib import Path

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(line_buffering=True)


def die(message, code=1):
    print(message)
    raise SystemExit(code)


def git_lines(args, repo_root):
    result = subprocess.run(
        ["git", *args],
        cwd=str(repo_root),
        stdout=subprocess.PIPE,
        text=True,
        errors="replace",
    )
    if result.returncode != 0:
        return []
    return [line for line in result.stdout.splitlines() if line]


def file_hash(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description="Format uncommitted Odin files with odinfmt.")
    parser.add_argument("--check", action="store_true", help="Exit 1 if anything had to be rewritten.")
    args = parser.parse_args()

    repo_root = Path(__file__).resolve().parent.parent
    config = repo_root / "odinfmt.json"

    if not config.exists():
        die(f"missing {config}", 2)

    # Tracked files with pending edits, plus new files. `git status` collapses
    # untracked directories, which would hide the Odin files inside them.
    files = []
    files += git_lines(["diff", "--name-only", "--diff-filter=ACMR", "--", "*.odin"], repo_root)
    files += git_lines(["ls-files", "--others", "--exclude-standard", "--", "*.odin"], repo_root)
    files = sorted(set(f for f in files if f))

    if not files:
        print("format: no changed Odin files")
        return 0

    rewritten = []
    for file in files:
        full = repo_root / file
        if not full.exists():
            continue
        before = file_hash(full)
        try:
            result = subprocess.run(
                ["odinfmt", f"-path:{full}", f"-config:{config}", "-w"],
                cwd=str(repo_root),
                stdout=subprocess.DEVNULL,
            )
        except OSError as exc:
            print(f"odinfmt failed on {file}: {exc}")
            return 2
        if result.returncode != 0:
            print(f"odinfmt failed on {file}")
            return 2
        after = file_hash(full)
        if before != after:
            rewritten.append(file)

    for file in rewritten:
        print(f"  formatted {file}")
    print(f"format: {len(rewritten)} of {len(files)} file(s) rewritten")

    if args.check and rewritten:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
