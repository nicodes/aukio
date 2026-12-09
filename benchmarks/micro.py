"""Runtime microbenchmarks: Aukio against Tokio's current-thread runtime (a measurement, not a test).

    python benchmarks/run.py micro [--runs 7] [--cores 1] [--only spawn,timers] [--baseline PATH-TO-AUKIO-MICRO]

Builds benchmarks/micro (Aukio) and benchmarks/reference's tokio-micro, then runs every benchmark in turn, interleaving the
programs inside each round, and prints the median of the runs with the spread. Benchmarks: spawn then join in batches,
spawn then join one at a time, timers armed on one millisecond in a scrambled order (arm and fire cost, at 10 000 to 1 000 000 timers),
timers spread over time (CPU time per timer), channel throughput, wake-to-run through Notify, resident memory per idle
task and the time to accept connections. --baseline adds a second Aukio binary (built from another commit) as a third
column, for before and after. Linux only; set AUKIO_BENCH_CORES (default 1) to pin every process. Never run it on a
shared CI runner: write the machine and the date next to the numbers.
"""

import argparse
import os
import re
import resource
import shutil
import statistics
import subprocess
import sys
import time

sys.path.insert(0, str(__import__("pathlib").Path(__file__).resolve().parent.parent / "tools"))
from common import ARTIFACTS, EXE, ROOT, goose_binary, goose_env, run

REFERENCE = ROOT / "benchmarks" / "reference"
OUT = __import__("pathlib").Path(os.environ.get("AUKIO_BENCH_OUT", str(ARTIFACTS)))
TARGET = OUT / "bench-target"


def build():
    OUT.mkdir(parents=True, exist_ok=True)
    aukio = OUT / f"aukio-micro{EXE}"
    run([goose_binary(), "build", "benchmarks/micro/main.goose", "-o", aukio])
    env = dict(goose_env(), CARGO_TARGET_DIR=str(TARGET))
    run(["cargo", "build", "--release", "--manifest-path", REFERENCE / "Cargo.toml"], env=env)
    return aukio, TARGET / "release" / "tokio-micro"


def pinned(command, cores):
    return ["taskset", "-c", cores, *map(str, command)] if cores and shutil.which("taskset") else list(map(str, command))


def one(binary, bench, n, spread, cores, limit=900):
    command = pinned([binary, bench, n] + ([spread] if spread else []), cores)
    began = os.times()
    done = subprocess.run(command, capture_output=True, text=True, timeout=limit)
    ended = os.times()
    if done.returncode != 0:
        raise SystemExit(f"{command} failed: {done.stderr}")
    cpu = (ended.children_user - began.children_user) + (ended.children_system - began.children_system)
    return done.stdout, cpu


def number_after(text, word):
    return float(re.search(rf"{word} (\d+)", text).group(1))


def idle_rss(binary, n, cores):
    base = subprocess.Popen(pinned([binary, "idle", 1], cores), stdout=subprocess.PIPE, text=True)
    base.stdout.readline()
    with open(f"/proc/{base.pid}/status") as handle:
        rss1 = int(re.search(r"VmRSS:\s+(\d+)", handle.read()).group(1))
    base.kill()
    base.wait()
    process = subprocess.Popen(pinned([binary, "idle", n], cores), stdout=subprocess.PIPE, text=True)
    process.stdout.readline()
    with open(f"/proc/{process.pid}/status") as handle:
        rss = int(re.search(r"VmRSS:\s+(\d+)", handle.read()).group(1))
    process.kill()
    process.wait()
    return (rss - rss1) * 1024 / (n - 1)


def spread_text(values, unit=""):
    return f"{statistics.median(values):.0f}{unit} ({min(values):.0f}-{max(values):.0f})"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=7)
    parser.add_argument("--cores", default=os.environ.get("AUKIO_BENCH_CORES", "1"))
    parser.add_argument("--only", default="")
    parser.add_argument("--baseline")
    parser.add_argument("--json")
    options = parser.parse_args()
    if sys.platform != "linux":
        raise SystemExit("the microbenchmarks run on Linux only")
    aukio, tokio = build()
    programs = [("aukio", aukio), ("tokio", tokio)]
    if options.baseline:
        programs.insert(0, ("aukio-base", options.baseline))
    wanted = set(filter(None, options.only.split(",")))
    cases = [
        ("spawn+join, batches of 1000 (ns/op)", "spawn", 200000, None, "spawn", None),
        ("spawn+join, one at a time (ns/op)", "spawn_seq", 200000, None, "spawn_seq", None),
        ("channel(64) send+recv (ns/msg)", "channel", 2000000, None, "channel", None),
        ("Notify ping-pong round trip (ns)", "pingpong", 1000000, None, "pingpong", None),
    ]
    for n in (10000, 100000, 1000000):
        cases.append((f"timers, {n} armed in 1 ms: arm (ns/timer)", "timers", n, 1, "timers", "arm"))
        cases.append((f"timers, {n} armed in 1 ms: fire (ns/timer)", "timers", n, 1, "timers", "fire"))
    cases.append(("timers, 100000 spread over 5 s: CPU seconds in all", "timers", 100000, 5000, "timers_spread", "cpu"))
    rows = []
    print(f"{'benchmark':<58}" + "".join(f"{name:>26}" for name, _ in programs))
    for label, bench, n, spread, key, field in cases:
        if wanted and key not in wanted:
            continue
        results = {name: [] for name, _ in programs}
        for _ in range(options.runs if n < 1000000 else 3):
            for name, binary in programs:
                if results[name] is None or (name == "aukio-base" and n >= 1000000 and len(results[name]) >= 1):
                    continue
                try:
                    out, cpu = one(binary, bench, n, spread, options.cores, 150 if name == "aukio-base" else 900)
                except subprocess.TimeoutExpired:
                    results[name] = None
                    continue
                if field == "cpu":
                    results[name].append(cpu * 1000)
                elif field in ("arm", "fire"):
                    results[name].append(number_after(out, field))
                else:
                    results[name].append(float(re.search(r" (\d+) ns", out).group(1)))
        unit = "ms" if field == "cpu" else ""
        rows.append({"name": label, "runs": results})
        print(f"{label:<58}" + "".join(f"{'> 150 s' if results[name] is None else spread_text(results[name], unit):>26}" for name, _ in programs), flush=True)
    if not wanted or "idle" in wanted:
        for n in (10000, 100000, 1000000):
            cells = []
            for name, binary in programs:
                values = [idle_rss(binary, n, options.cores) for _ in range(3)]
                cells.append(spread_text(values))
                rows.append({"name": f"idle sleeping task, {n} tasks, {name} (bytes each)", "runs": {name: values}})
            print(f"{'idle sleeping task, ' + str(n) + ' tasks (bytes each)':<58}" + "".join(f"{c:>26}" for c in cells), flush=True)

    if options.json:
        import json
        with open(options.json, "w", encoding="utf-8") as handle:
            json.dump({"cores": options.cores, "runs": options.runs, "rows": rows}, handle, indent=1)


if __name__ == "__main__":
    main()
