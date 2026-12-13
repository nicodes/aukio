"""`aukio::remove_tree` on trees of a stated size: time and peak memory (a measurement, not a test).

    python benchmarks/run.py fs [--runs 5] [--cores 0] [--json PATH]

Builds benchmarks/fs and, for every run, builds the tree in a fresh folder under .artifacts (on the same file system
as the checkout), then removes it in a new process, pinned with taskset. The time is measured inside the program around
the calls (`aukio::now`), so it leaves out the process start; the peak memory is the process's maximum resident set
(`wait4`), the whole program included. Aukio only: there is no reference program (neither Tokio nor the Rust standard
library has a removal that refuses to follow links). Linux only, like the other benchmarks.
"""

import argparse
import json
import os
import shutil
import statistics
import subprocess
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "tools"))
from common import ARTIFACTS, EXE, goose_binary, goose_env, run

OUT = Path(os.environ.get("AUKIO_BENCH_OUT", str(ARTIFACTS)))
FILES = 30000


def wide(root):
    root.mkdir()
    for k in range(FILES):
        (root / f"f{k}").write_bytes(b"")


def folders(root):
    root.mkdir()
    for d in range(300):
        sub = root / f"d{d}"
        sub.mkdir()
        for k in range(100):
            (sub / f"f{k}").write_bytes(b"")


def chain(root):
    here = root
    for _ in range(500):
        here.mkdir()
        (here / "f").write_bytes(b"")
        here = here / "d"


# Name, the tree, its entries below the root, the program's mode and its entry limit.
CASES = [
    (f"{FILES:,} empty files in one folder, one call", wide, FILES, "once", 100000),
    ("300 folders of 100 empty files, one call", folders, 30300, "once", 100000),
    ("a chain of 500 folders with a file in each, one call", chain, 999, "once", 100000),
    (f"{FILES:,} empty files in one folder, 300 entries a call until done", wide, FILES, "loop", 300),
]


def pinned(command, cores):
    return ["taskset", "-c", cores, *map(str, command)] if cores and shutil.which("taskset") else list(map(str, command))


def measure(binary, mode, root, limit, cores):
    process = subprocess.Popen(pinned([binary, mode, root, limit], cores), stdout=subprocess.PIPE, text=True)
    out = process.stdout.read()
    process.stdout.close()
    _pid, status, usage = os.wait4(process.pid, 0)
    if status != 0:
        raise SystemExit(f"{binary} {mode} {root} failed: {out}")
    return out.split(), usage.ru_maxrss


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--runs", type=int, default=5)
    parser.add_argument("--cores", default=os.environ.get("AUKIO_BENCH_CORES", "0"))
    parser.add_argument("--json")
    options = parser.parse_args()
    OUT.mkdir(parents=True, exist_ok=True)
    binary = OUT / f"aukio-fs{EXE}"
    run([goose_binary(), "build", "benchmarks/fs/main.goose", "-o", binary], env=goose_env())
    scratch = OUT / "fs-trees"
    rows = []
    for name, make, entries, mode, limit in CASES:
        times, peaks, calls, longest = [], [], [], []
        for _ in range(options.runs):
            shutil.rmtree(scratch, ignore_errors=True)
            scratch.mkdir(parents=True)
            root = scratch / "tree"
            make(root)
            words, peak = measure(binary, mode, root, limit, options.cores)
            if words[1] != "TreeEnd.Done" or os.path.lexists(root):
                raise SystemExit(f"{name}: the tree was not removed: {' '.join(words)}")
            if mode == "once":
                assert int(words[2]) == entries + 1, words
                times.append(int(words[3]) / 1e6)
            else:
                assert int(words[3]) == entries + 1, words
                times.append(int(words[4]) / 1e6)
                calls.append(int(words[2]))
                longest.append(int(words[5]) / 1e6)
            peaks.append(peak)
        row = {"name": name, "entries": entries + 1, "ms": times, "peak_kib": peaks}
        if calls:
            row["calls"] = calls
            row["longest_call_ms"] = longest
        rows.append(row)
        extra = f", {statistics.median(calls):.0f} calls, longest {statistics.median(longest):.2f} ms" if calls else ""
        print(f"{name:<70} {statistics.median(times):9.1f} ms ({min(times):.1f}-{max(times):.1f}), "
              f"peak {statistics.median(peaks):.0f} KiB{extra}", flush=True)
    shutil.rmtree(scratch, ignore_errors=True)
    if options.json:
        with open(options.json, "w", encoding="utf-8") as handle:
            json.dump({"cores": options.cores, "runs": options.runs, "rows": rows}, handle, indent=1)


if __name__ == "__main__":
    sys.exit(main())
