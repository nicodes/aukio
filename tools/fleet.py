"""Build Loon, Emden and Gabble against Aukio's pinned Goose, so a pin bump that breaks a sibling library is caught here.

Each library is cloned at a release tag whose commit is pinned below, into .artifacts/fleet, and its own checks run
with the Goose on the PATH (the one tools/setup_goose.py built from goose.pin). The libraries target the Goose
release in their own Mise files; this proves they still compile and pass at Aukio's pin. Needs the network and a C
compiler (Gabble's playback and synthesis tests build the SDL audio package). Not part of `mise run test`.
"""

import shutil
import subprocess
import sys

from common import ARTIFACTS, ROOT, goose_binary, goose_env, os_name, run

FLEET = ARTIFACTS / "fleet"

# name: (repository, tag, commit the tag must point at)
LIBRARIES = {
    "loon": ("https://github.com/nicodes/loon.git", "v0.3.0", "a81237437c8ad9e265cccbb6e5d32b4c7abf053e"),
    "emden": ("https://github.com/nicodes/emden.git", "v0.1.0", "9ba0d35a42292968274e0cdde5f7ad8de95bda50"),
    "gabble": ("https://github.com/nicodes/gabble.git", "v0.4.0", "2a2d997806d7ea6ee7b236870d7e872cf43b2d8d"),
}


def fetch(name):
    url, tag, commit = LIBRARIES[name]
    target = FLEET / name
    shutil.rmtree(target, ignore_errors=True)
    run(["git", "-c", "advice.detachedHead=false", "clone", "--quiet", "--depth", "1", "--branch", tag, url, target])
    head = subprocess.run(["git", "-C", str(target), "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    if head != commit:
        raise SystemExit(f"{name} {tag} is at {head}, not the pinned {commit}: review the new commit, then update tools/fleet.py")
    return target


def goose(target, *args, stdout=None):
    # The cloned repositories carry their own mise.toml; trusting that directory keeps a Mise shim for cmake (which
    # building a bundled Goose package runs from inside the clone) from refusing to start.
    env = dict(goose_env(), MISE_TRUSTED_CONFIG_PATHS=str(FLEET))
    done = run([goose_binary(), *args], cwd=target, env=env, check=False, stdout=stdout, text=True)
    if done.returncode != 0:
        raise SystemExit(f"goose {' '.join(args)} failed in {target.name}")
    return done


def loon():
    target = fetch("loon")
    for directory in ("tests", "examples/picker", "tools/examples"):
        goose(target, "run", "tools/gen_platform.goose", "--", directory, "loon", "loon.terminal")
    skip = "terminal_windows" if os_name() != "windows" else "terminal_posix"
    for suite in sorted((target / "tests").glob("*.goose")):
        if suite.stem != skip:
            goose(target, "run", "--debug", f"tests/{suite.name}")
    if os_name() != "windows":
        loon_with_aukio(target)


def loon_with_aukio(target):
    """An Aukio program that also uses Loon, with the signal agreement: tests/loon/main.goose imports the clone."""
    program = ROOT / "tests" / "loon"
    run([goose_binary(), "run", "tools/gen_platform.goose", "--", str(program), os_name()], cwd=ROOT, env=goose_env())
    env = dict(goose_env(), MISE_TRUSTED_CONFIG_PATHS=str(FLEET))
    run([goose_binary(), "run", "tools/gen_platform.goose", "--", str(program), "loon", "loon.terminal"], cwd=target, env=env)
    done = run([goose_binary(), "run", "--debug", "tests/loon/main.goose"], cwd=ROOT, env=env, text=True, stdout=subprocess.PIPE)
    want = (ROOT / "tests" / "expected" / "loon.out").read_text(encoding="utf-8")
    if done.stdout.replace("\r", "") != want:
        raise SystemExit(f"tests/loon/main.goose printed unexpected output\n--- expected\n{want}--- actual\n{done.stdout}")


def emden():
    target = fetch("emden")
    for entry in ("emden.goose", "examples/movement.goose", "examples/spatial.goose", "examples/grid/cli.goose",
                  "examples/benchmark.goose"):
        goose(target, "check", entry)
    goose(target, "run", "--debug", "tests/core.goose")
    replay = subprocess.run([goose_binary(), "run", "--debug", "examples/grid/cli.goose", "--", "--replay"], cwd=target,
                            env=goose_env(), capture_output=True, text=True)
    if replay.returncode != 0 or replay.stdout.replace("\r", "") != (target / "tests" / "grid-replay.txt").read_text(encoding="utf-8"):
        raise SystemExit("emden's grid replay differs from its recording")


def gabble():
    target = fetch("gabble")
    for entry in ("gabble.goose", "playback.goose", "synth.goose"):
        goose(target, "check", entry)
    for suite in ("codec", "formats", "playback", "synth", "security"):
        goose(target, "run", "--debug", f"tests/{suite}.goose")


STEPS = {"loon": loon, "emden": emden, "gabble": gabble}


def main(argv):
    wanted = argv[1:] or list(STEPS)
    for name in wanted:
        if name not in STEPS:
            raise SystemExit(f"usage: python tools/fleet.py [{'|'.join(STEPS)}]")
        STEPS[name]()
        print(f"ok {name} {LIBRARIES[name][1]} builds and passes at the pinned Goose")


if __name__ == "__main__":
    main(sys.argv)
