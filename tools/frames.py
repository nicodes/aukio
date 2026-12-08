"""Report and budget the size of every task frame (the `aukio::Cell` of each coroutine) in the programs.

A coroutine frame holds its arguments, its locals and the frames of every coroutine it calls, and it is copied in and
out at each yield of a nested call, so big frames cost resume time and memory per task. The sizes come from the C
that Goose generates (`goose -o`, which needs no C compiler): the structs are packed, so a size is the sum of its
fields, with pointers eight bytes wide on every 64-bit runner."""

import re
import sys
import tempfile
from pathlib import Path

import subprocess

from common import ROOT, goose_binary, goose_env

# No frame in the examples and tests may be larger than this many bytes. The deepest, tests/unit/comb.goose's
# `nesting`, is about 4 KiB: four combinators inside each other. Raise the budget on purpose, with the reason.
BUDGET = 8192

SCALARS = {
    "uint8_t": 1, "int8_t": 1, "uint16_t": 2, "int16_t": 2, "uint32_t": 4, "int32_t": 4, "float": 4,
    "uint64_t": 8, "int64_t": 8, "double": 8, "gs_u64": 8, "gs_i64": 8, "gs_i32": 4, "gs_u32": 4,
    "gs_u16": 2, "gs_i16": 2, "gs_u8": 1, "gs_i8": 1, "gs_f64": 8, "gs_f32": 4,
}
HEAD = re.compile(r"(?:typedef\s+)?struct\s*(\w*)\s*\{")
FIELD = re.compile(r"^\s*(?:struct\s+)?([\w ]+?)\s*(\**)\s*(\w+)\s*(?:\[(\d+)\])?\s*$")


def block_end(text, start):
    """The index of the brace that closes the one opened just before `start`."""
    depth = 1
    for index in range(start, len(text)):
        if text[index] == "{":
            depth += 1
        elif text[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    raise ValueError("unbalanced braces in the generated C")


def members(body):
    """Split a struct body into fields; a nested union becomes ("union", [alternatives])."""
    fields, index = [], 0
    while index < len(body):
        union = re.compile(r"\s*union\s*\{").match(body, index)
        if union:
            end = block_end(body, union.end())
            fields.append(("union", members(body[union.end():end]), 1))
            index = body.index(";", end) + 1
            continue
        stop = body.find(";", index)
        if stop < 0:
            break
        part = body[index:stop].strip()
        index = stop + 1
        if not part:
            continue
        field = FIELD.match(part)
        fields.append((field.group(1).strip(), len(field.group(2)), int(field.group(4) or 1)) if field else (part, -1, 1))
    return fields


def parse(text):
    """Map each struct name to its field list: (type, pointer stars, count)."""
    structs, position = {}, 0
    while True:
        match = HEAD.search(text, position)
        if match is None:
            return structs
        end = block_end(text, match.end())
        trailer = re.compile(r"\s*(\w*)\s*;").match(text, end + 1)
        name = (trailer.group(1) if trailer else "") or match.group(1)
        fields = members(text[match.end():end])
        structs[name] = fields
        if match.group(1):
            structs.setdefault(match.group(1), fields)
        position = end + 1


def size_of(name, structs, cache):
    if name in cache:
        return cache[name]
    if name in SCALARS:
        return SCALARS[name]
    if name not in structs:
        raise ValueError(f"unknown type {name}")
    total = fields_size(structs[name], structs, cache)
    cache[name] = total
    return total


def fields_size(fields, structs, cache):
    total = 0
    for kind, stars, count in fields:
        if kind == "union":
            total += max([fields_size([f], structs, cache) for f in stars] or [0])
            continue
        if stars < 0:
            raise ValueError(f"cannot read the field {kind!r} of a struct")
        total += (8 if stars else size_of(kind, structs, cache)) * count
    return total


def frame_sizes(program):
    """The frame size of every task kind in `program`, by kind name."""
    with tempfile.TemporaryDirectory(prefix="aukio-frames-") as scratch:
        target = Path(scratch) / "out.c"
        done = subprocess.run([goose_binary(), "-o", str(target), program], cwd=ROOT, env=goose_env(),
                              capture_output=True, text=True, timeout=300)
        if done.returncode != 0 or not target.exists():
            raise AssertionError(f"{program} did not compile\n{done.stdout}{done.stderr}")
        structs = parse(target.read_text(encoding="utf-8", errors="replace"))
    cache, sizes = {}, {}
    for name, fields in structs.items():
        match = re.fullmatch(r"aukio_Cell_g\d+_(\w+?)_g(?:_\d+)?", name)
        if match and len(fields) == 1:
            sizes[match.group(1)] = size_of(fields[0][0], structs, cache)
    return dict(sorted(sizes.items(), key=lambda item: -item[1]))


# Runtime-owned bytes per idle connection, from array element sizes: the task's head (its cell header and up to nine
# registrations) and the connection's reactor source. N-MEM-1: at most this many. The task frame and the application's own
# state are not counted.
CONNECTION_BUDGET = 128


def connection_bytes(program):
    """(head, source) sizes in bytes of the runtime's per-task and per-source records, as `program` compiles them."""
    with tempfile.TemporaryDirectory(prefix="aukio-frames-") as scratch:
        target = Path(scratch) / "out.c"
        done = subprocess.run([goose_binary(), "-o", str(target), program], cwd=ROOT, env=goose_env(),
                              capture_output=True, text=True, timeout=300)
        if done.returncode != 0 or not target.exists():
            raise AssertionError(f"{program} did not compile\n{done.stdout}{done.stderr}")
        structs = parse(target.read_text(encoding="utf-8", errors="replace"))
    cache = {}
    found = {}
    for name in structs:
        for key in ("Head", "Source"):
            if re.fullmatch(rf"aukio_detail_{key}_g\d+", name):
                found[key] = size_of(name, structs, cache)
    return found["Head"], found["Source"]


def report_connection(program="examples/echo/main.goose", show=True):
    head, source = connection_bytes(program)
    if show:
        print(f"runtime memory per idle connection: {head} (task head) + {source} (reactor source) = {head + source} bytes, budget {CONNECTION_BUDGET}")
    if head + source > CONNECTION_BUDGET:
        raise AssertionError(f"runtime memory per idle connection is {head + source} bytes, over the budget of {CONNECTION_BUDGET}")


def report(programs, budget=BUDGET, show=True):
    worst = {}
    for program in programs:
        for kind, size in frame_sizes(program).items():
            worst[kind] = max(size, worst.get(kind, 0))
    worst = dict(sorted(worst.items(), key=lambda item: -item[1]))
    over = {kind: size for kind, size in worst.items() if size > budget}
    if show:
        print(f"frame sizes in bytes, largest first (budget {budget})")
        for kind, size in list(worst.items())[:12]:
            print(f"  {size:6d}  {kind}")
    if over:
        raise AssertionError("frames over budget: " + ", ".join(f"{k} {v}" for k, v in over.items()))


if __name__ == "__main__":
    report(sys.argv[1:] or [str(p.relative_to(ROOT)) for p in sorted((ROOT / "examples").glob("*/main.goose"))])
