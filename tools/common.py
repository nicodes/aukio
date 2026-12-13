"""Helpers shared by Aukio's development scripts (never part of the Goose package)."""

from pathlib import Path
import os
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
ARTIFACTS = ROOT / ".artifacts"
EXE = ".exe" if os.name == "nt" else ""

# Every directory holding a program that imports `platform.aukio`, relative to the repository root.
PLATFORM_PROGRAMS = (
    "examples/hello", "examples/echo", "examples/client", "examples/gameloop", "examples/timeouts", "examples/channels", "examples/simulation", "examples/supervisor",
    "tests/net", "tests/process", "tests/fs", "benchmarks/echo", "benchmarks/micro", "benchmarks/fs", "tests/platform", "tests/layout/app", "tests/unit", "tests/sim", "tests/security", "tests/terminal", "tests/real", "benchmarks/resume",
)


def os_name():
    """The operating system as the platform generator spells it; Mise's `os()` uses the same words."""
    if sys.platform.startswith("linux"):
        return "linux"
    if sys.platform == "darwin":
        return "macos"
    if sys.platform in ("win32", "cygwin", "msys"):
        return "windows"
    raise SystemExit(f"unsupported operating system: {sys.platform}")


def pinned_commit():
    for line in (ROOT / "goose.pin").read_text(encoding="utf-8").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            if len(line) != 40 or any(c not in "0123456789abcdef" for c in line):
                raise SystemExit("goose.pin must hold a full 40-character lowercase commit hash")
            return line
    raise SystemExit("goose.pin holds no commit")


def goose_binary():
    """The compiler on the PATH, or the one tools/setup_goose.py built."""
    found = shutil.which("goose")
    if found:
        return found
    built = ARTIFACTS / "goose-build" / f"goose{EXE}"
    if built.exists():
        return str(built)
    raise SystemExit("goose is not available: run `mise run setup`")


def goose_env():
    """The environment for Goose programs: the compiler is on the PATH, so programs that start `goose` find it."""
    env = dict(os.environ)
    env.setdefault("GOOSE_HOME", str(ARTIFACTS / "goose"))
    if not shutil.which("goose"):
        env["PATH"] = str(ARTIFACTS / "goose-build") + os.pathsep + env.get("PATH", "")
    return env


def run(command, **kwargs):
    kwargs.setdefault("cwd", ROOT)
    kwargs.setdefault("env", goose_env())
    kwargs.setdefault("check", True)
    return subprocess.run([str(part) for part in command], **kwargs)
