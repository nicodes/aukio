"""Runs the benchmarks and writes benchmarks/results/<date>-v<version>.json (a measurement, not a test).

    python benchmarks/run.py [name ...]      names: resume, micro, echo (default: all)

Every benchmark pins its processes with taskset (AUKIO_BENCH_CORES, default 0-4 for the load generator and servers), interleaves
the Aukio and Tokio programs inside each round and keeps the raw runs, the medians and the spread. Linux only; never part of
`mise run test`.
"""

import datetime
import json
import os
import platform
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
NAMES = ("resume", "micro", "echo")


def text(command):
    try:
        return subprocess.run(command, capture_output=True, text=True, cwd=ROOT).stdout.strip()
    except OSError:
        return ""


def version():
    match = re.search(r'aukio@v?(\d+\.\d+\.\d+)', (ROOT / "README.md").read_text(encoding="utf-8"))
    tag = text(["git", "describe", "--tags", "--abbrev=0"]).lstrip("v")
    return tag or (match.group(1) if match else "dev")


def main():
    wanted = sys.argv[1:] or list(NAMES)
    unknown = [name for name in wanted if name not in NAMES]
    if unknown:
        raise SystemExit(f"unknown benchmark {unknown}; choose from {', '.join(NAMES)}")
    cores = os.environ.get("AUKIO_BENCH_CORES", "0-4")
    env = dict(os.environ, AUKIO_BENCH_CORES=cores)
    results = {
        "date": datetime.date.today().isoformat(),
        "machine": platform.processor() or platform.machine(),
        "os": platform.platform(),
        "kernel": platform.release(),
        "commit": text(["git", "rev-parse", "HEAD"]),
        "pinning": f"taskset -c {cores}",
        "compilers": {"cargo": text(["cargo", "--version"]), "cc": text(["cc", "--version"]).split("\n")[0]},
        "reference": {"tokio": text(["grep", "-A1", 'name = "tokio"', str(HERE / "reference" / "Cargo.lock")]).replace("\n", " ")},
        "benchmarks": {},
    }
    for name in wanted:
        out = HERE / f".{name}.json"
        command = [sys.executable, "-I", str(HERE / f"{name}.py")]
        if name in ("micro", "echo"):
            command += ["--json", str(out)]
        done = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True)
        sys.stdout.write(done.stdout)
        if done.returncode != 0:
            sys.stderr.write(done.stderr)
            raise SystemExit(f"{name} failed")
        data = json.loads(out.read_text()) if out.exists() else {"output": done.stdout}
        if out.exists():
            out.unlink()
        results["benchmarks"][name] = data
    target = HERE / "results"
    target.mkdir(exist_ok=True)
    path = target / f"{results['date']}-v{version()}.json"
    path.write_text(json.dumps(results, indent=1), encoding="utf-8")
    print(f"wrote {path.relative_to(ROOT)}")


if __name__ == "__main__":
    main()
