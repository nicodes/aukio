"""Aukio's repository checks that Goose's own formatter and checker do not cover.

1. The product is pure Goose: no tracked file is C, C++, Objective-C or another compiled source. The one exception is
   benchmarks/reference, the Rust Tokio server and load generator of the echo comparison (development only, not in the package).
2. The only tracked Markdown file is the root README.md.
3. The public site in docs/ ships the repository's own examples and platform generator byte for byte, and the README
   carries the digest of the reviewed source it was generated from.
"""

from pathlib import Path
import hashlib
import re
import subprocess
import sys

from common import ROOT

BENCH_REFERENCE = Path("benchmarks/reference")
FOREIGN_SOURCE = {".c", ".h", ".cc", ".cpp", ".cxx", ".hpp", ".m", ".mm", ".rs", ".zig", ".s", ".asm"}


def tracked_files():
    done = subprocess.run(["git", "ls-files"], cwd=ROOT, capture_output=True, text=True, check=True)
    return [Path(line) for line in done.stdout.splitlines() if line and (ROOT / line).exists()]


def check_tree():
    problems = []
    for path in tracked_files():
        # The comparison benchmark's Tokio server and load generator are Rust, and development only (benchmarks/reference is
        # excluded from the package by aukio.build); nothing else may be foreign source.
        if path.suffix.lower() in FOREIGN_SOURCE and BENCH_REFERENCE not in path.parents:
            problems.append(f"{path}: Aukio's product is pure Goose, with no {path.suffix} source")
        if path.suffix.lower() in {".md", ".markdown"} and path != Path("README.md"):
            problems.append(f"{path}: the root README.md is the only tracked Markdown file")
    return problems


EXAMPLES = ("hello", "echo", "client", "gameloop", "timeouts", "channels", "simulation", "supervisor")
README_HEADER = re.compile(
    r"\A<!-- Generated from private documentation source\. Do not edit directly\. Source SHA256: ([0-9a-f]{64}) -->\n\n"
)


def check_docs():
    problems = []
    assets = ROOT / "docs" / "assets"
    for example in EXAMPLES:
        for name in ("main", "tasks"):
            published = assets / f"{example}-{name}.goose"
            if not published.is_file() or published.read_bytes() != (ROOT / "examples" / example / f"{name}.goose").read_bytes():
                problems.append(f"docs/assets/{published.name} differs from examples/{example}/{name}.goose: refresh the site")
    generator = assets / "gen_platform.goose"
    if not generator.is_file() or generator.read_bytes() != (ROOT / "tools" / "gen_platform.goose").read_bytes():
        problems.append("docs/assets/gen_platform.goose differs from tools/gen_platform.goose: refresh the site")
    if not (ROOT / "docs" / ".nojekyll").is_file():
        problems.append("docs/.nojekyll is missing")
    readme = (ROOT / "README.md").read_bytes()
    header = README_HEADER.match(readme.decode("utf-8"))
    if not header:
        problems.append("README.md lacks the generated-source header")
    elif hashlib.sha256(readme[header.end():]).hexdigest() != header.group(1):
        problems.append("README.md does not match the source digest in its header")
    return problems


def main():
    problems = check_tree() + check_docs()
    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print("Tree and documentation checks passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
