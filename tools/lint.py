"""Aukio's repository checks that Goose's own formatter and checker do not cover.

1. Every non-generic top-level `coro fn` in the package has a layout anchor in a frames.goose, and every anchor
   names a coroutine (draft 2 in the project's upstream notes).
2. The product is pure Goose: no tracked file is C, C++, Objective-C or another compiled source.
3. The only tracked Markdown file is the root README.md.
"""

from pathlib import Path
import re
import subprocess
import sys

from common import ROOT

PACKAGE = ("aukio.goose", "src", "sys")
COROUTINE = re.compile(r"^coro\s+fn\s+(\w+)\s*(<)?\s*\(", re.MULTILINE)
ANCHOR = re.compile(r"^var\s+(\w+)\s*:\s*(\w+)\[\.\.1\]\s*=\s*\[\];", re.MULTILINE)
FOREIGN_SOURCE = {".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".m", ".mm", ".rs", ".zig", ".s", ".asm"}


def package_files():
    for entry in PACKAGE:
        path = ROOT / entry
        yield from [path] if path.is_file() else sorted(path.rglob("*.goose"))


def check_anchors():
    problems = []
    coroutines, anchors = {}, {}
    for path in package_files():
        text = path.read_text(encoding="utf-8")
        for match in COROUTINE.finditer(text):
            if not match.group(2):
                coroutines[match.group(1)] = path.relative_to(ROOT)
        if path.name == "frames.goose":
            for match in ANCHOR.finditer(text):
                anchors[match.group(1)] = match.group(2)
    for name, path in coroutines.items():
        expected = "aukio_anchor_" + name.removeprefix("aukio_")
        if not name.startswith("aukio_"):
            problems.append(f"{path}: coroutine {name} is not named aukio_*")
        elif anchors.get(expected) != name:
            problems.append(f"{path}: coroutine {name} has no layout anchor `var {expected}: {name}[..1] = [];`")
    for anchor, target in anchors.items():
        if target not in coroutines:
            problems.append(f"frames.goose: anchor {anchor} names {target}, which is not a non-generic coroutine")
    return problems


def tracked_files():
    done = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True, check=True)
    return [Path(line) for line in done.stdout.splitlines() if line and (ROOT / line).exists()]


def check_tree():
    problems = []
    for path in tracked_files():
        if path.suffix.lower() in FOREIGN_SOURCE:
            problems.append(f"{path}: Aukio's product is pure Goose, with no {path.suffix} source")
        if path.suffix.lower() in {".md", ".markdown"} and path != Path("README.md"):
            problems.append(f"{path}: the root README.md is the only tracked Markdown file")
    return problems


def main():
    problems = check_anchors() + check_tree()
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print("Layout anchors and tree checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
