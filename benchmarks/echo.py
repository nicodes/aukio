"""Measure Aukio's echo server against an equivalent Tokio program (a measurement, not a test).

    python benchmarks/run.py echo [--runs 10] [--secs 2] [--rates 25000,50000,...] [--idle 10000,100000] [--json FILE]

Builds benchmarks/echo (Aukio) and benchmarks/reference (a Tokio current-thread echo server and an open-loop load generator that is
independent of both servers), then for each server reports: round-trip time of one connection; for a ladder of request rates,
the latency percentiles of an open-loop run (the median of several runs, with the spread); server CPU time per request; and
the server's resident memory with many idle connections. Linux only; needs a C compiler, Cargo and `taskset` (the servers
and the load generator are pinned to separate cores when the machine has at least 12; set AUKIO_BENCH_SERVER_CORE and
AUKIO_BENCH_LOAD_CORES, for example `2` and `8-11`, to choose them). Never run it on a shared CI runner: write the
machine and the date next to the numbers.
"""

import argparse
import json
import os
import platform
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
    aukio = OUT / f"aukio-echo{EXE}"
    run([goose_binary(), "build", "benchmarks/echo/main.goose", "-o", aukio])
    env = dict(goose_env(), CARGO_TARGET_DIR=str(TARGET))
    run(["cargo", "build", "--release", "--manifest-path", REFERENCE / "Cargo.toml"], env=env)
    return aukio, TARGET / "release" / "tokio-echo", TARGET / "release" / "loadgen"


def pinned(command, cores):
    return ["taskset", "-c", cores, *command] if cores and shutil.which("taskset") else list(command)


class Server:
    def __init__(self, name, command, port, core):
        self.name, self.port = name, port
        self.process = subprocess.Popen(pinned([*map(str, command), str(port)], core), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        time.sleep(1.0)

    def cpu_seconds(self):
        with open(f"/proc/{self.process.pid}/stat") as handle:
            fields = handle.read().rsplit(")", 1)[1].split()
        return (int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK")

    def stop(self):
        self.process.kill()
        self.process.wait()


def loadgen(binary, cores, *args):
    done = subprocess.run(pinned([str(binary), *map(str, args)], cores), capture_output=True, text=True, timeout=600)
    if done.returncode != 0:
        raise SystemExit(f"loadgen failed: {done.stderr}")
    return done.stdout.strip()


def parse_load(line):
    words = line.split()
    values = {}
    for key in ("achieved", "p50", "p90", "p99", "p999", "max"):
        values[key] = float(words[words.index(key) + 1].rstrip("us"))
    return values


def median_spread(values):
    return statistics.median(values), min(values), max(values)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=10)
    parser.add_argument("--secs", type=float, default=2.0)
    parser.add_argument("--rates", default="25000,50000,75000,100000,125000,150000,200000,250000")
    parser.add_argument("--idle", default="10000,100000")
    parser.add_argument("--conns", type=int, default=64)
    parser.add_argument("--json")
    options = parser.parse_args()
    if sys.platform != "linux":
        raise SystemExit("the echo comparison runs on Linux only")
    aukio, tokio, generator = build()
    many = (os.cpu_count() or 1) >= 12
    server_core = os.environ.get("AUKIO_BENCH_SERVER_CORE", "2" if many else "")
    load_cores = os.environ.get("AUKIO_BENCH_LOAD_CORES", "8-11" if many else "")
    rates = [int(r) for r in options.rates.split(",") if r]
    idles = [int(n) for n in options.idle.split(",") if n]
    results = {"machine": platform.platform(), "cpus": os.cpu_count(), "runs": options.runs, "conns": options.conns, "servers": {}}
    for name, binary, port in (("aukio", aukio, 7878), ("tokio", tokio, 7879)):
        report = {"ping": [], "rates": {}, "idle": {}}
        server = Server(name, [binary], port, server_core)
        addr = f"127.0.0.1:{port}"
        try:
            for _ in range(options.runs):
                line = loadgen(generator, load_cores, "ping", addr, 2)
                words = line.split()
                report["ping"].append({"p50": float(words[words.index("p50") + 1].rstrip("us")), "p99": float(words[words.index("p99") + 1].rstrip("us"))})
            for rate in rates:
                runs = [parse_load(loadgen(generator, load_cores, "load", addr, options.conns, rate, options.secs, 64, 1, 4)) for _ in range(options.runs)]
                report["rates"][rate] = runs
                print(f"{name} {rate:>7}/s p50 {median_spread([r['p50'] for r in runs])[0]:.0f}us p99 {median_spread([r['p99'] for r in runs])[0]:.0f}us", flush=True)
            before = server.cpu_seconds()
            loadgen(generator, load_cores, "load", addr, options.conns, 100000, 8, 64, 0, 4)
            report["cpu_us_per_request"] = (server.cpu_seconds() - before) * 1e6 / (100000 * 8)
        finally:
            server.stop()
        for count in idles:
            fresh = Server(name, [binary], port, server_core)
            try:
                for attempt in range(3):
                    try:
                        line = loadgen(generator, load_cores, "idle", addr, count, fresh.process.pid)
                        break
                    except SystemExit:
                        # The earlier runs left the ephemeral ports in TIME_WAIT; wait for them to clear.
                        if attempt == 2:
                            raise
                        time.sleep(65)
                report["idle"][count] = line
                print(f"{name} {line}", flush=True)
            finally:
                fresh.stop()
        results["servers"][name] = report
    summarize(results, rates)
    if options.json:
        with open(options.json, "w", encoding="utf-8") as handle:
            json.dump(results, handle, indent=1)


def summarize(results, rates):
    print(f"\n{results['machine']}, {results['cpus']} CPUs, {results['conns']} connections, median of {results['runs']} runs (min-max)")
    print(f"{'rate':>8} " + " ".join(f"{name + ' p50':>16} {name + ' p99':>20}" for name in results["servers"]))
    for rate in rates:
        cells = []
        for report in results["servers"].values():
            runs = report["rates"][rate]
            p50 = median_spread([r["p50"] for r in runs])
            p99 = median_spread([r["p99"] for r in runs])
            cells.append(f"{p50[0]:>7.0f}us{'':>7}  {p99[0]:>7.0f}us ({p99[1]:.0f}-{p99[2]:.0f})")
        print(f"{rate:>8} " + " ".join(cells))
    for name, report in results["servers"].items():
        ping = median_spread([p["p50"] for p in report["ping"]])
        print(f"{name}: one connection round trip p50 {ping[0]:.1f}us ({ping[1]:.1f}-{ping[2]:.1f}), CPU {report['cpu_us_per_request']:.2f} us per request")


if __name__ == "__main__":
    main()
