"""Build every Aukio example as a native executable, in release and debug, and verify what it prints.

The platform files must exist (`mise run setup`). Executables land in .artifacts/build/<mode>/.
"""

import shutil
import sys

import frames
from common import ARTIFACTS, EXE, ROOT, goose_binary, run

EXAMPLES = ("hello", "echo", "client", "gameloop", "timeouts", "channels", "simulation")
# Examples that serve until stopped are built but not run here; tests/net drives the real server.
SERVERS = ("echo",)
OUTPUT = ARTIFACTS / "build"


def main():
    goose = goose_binary()
    shutil.rmtree(OUTPUT, ignore_errors=True)
    for mode, flags in (("release", []), ("debug", ["--debug"])):
        (OUTPUT / mode).mkdir(parents=True)
        for example in EXAMPLES:
            binary = OUTPUT / mode / f"aukio-{example}{EXE}"
            run([goose, "build", *flags, f"examples/{example}/main.goose", "-o", binary])
            if example in SERVERS:
                continue
            done = run([binary], capture_output=True, text=True, timeout=60)
            want = (ROOT / "tests" / "expected" / f"{example}.out").read_text(encoding="utf-8")
            if done.stdout != want:
                raise SystemExit(f"{mode} {example} printed unexpected output:\n{done.stdout}")
    frames.report([f"examples/{example}/main.goose" for example in EXAMPLES])
    print(f"Built and verified {len(EXAMPLES)} examples in release and debug in {OUTPUT}")


if __name__ == "__main__":
    sys.exit(main())
