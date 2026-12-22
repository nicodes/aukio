"""Generate Aukio's public page sources from templates, the repository's examples and its Goose source.

Run by docs-src/build.py.

Templates in `src/*.in.html` become `pages/*.html`, and the repository's examples and platform generator are copied
into `downloads/`, so the pages and the repository cannot differ. Directives:
  {{file:NAME}}     a downloadable program from downloads/ as a copyable listing
  {{output:NAME}}   the recorded output tests/expected/NAME.out of the checkout, as a terminal figure
  {{style}}         Aukio's site-local styles from src/local.css
  {{api-index}}     a linked index of every public symbol
  {{api}}           the API reference, generated from the checkout's Goose sources
  {{bench-meta}}    the measurement conditions of the newest benchmarks/results/*.json of the checkout
  {{bench-table}}   the runtime microbenchmark rows of that file (median, minimum-maximum) for every program
  {{bench-echo}}    the echo server latency ladder of that file
  {{bench-fs}}      the `remove_tree` rows of that file (time and peak memory per tree)

The API reference lists every public declaration of the package: the `namespace aukio` items, the `aukio::*`
coroutines, the deprecated top-level `aukio_*` wrappers, the `aukio_testing` simulation helpers and the `aukio_sys` backends. A declaration whose name starts with `detail_` is private. The description is
the `//` comment directly above the declaration; the build fails when a public declaration has none, and when a
page names an `aukio::`, `aukio_sys::`, `aukio_testing::` or `aukio_*` symbol that does not exist.
"""

import json
import re
import shutil
import statistics
import sys
from html import escape
from pathlib import Path

HERE = Path(__file__).resolve().parent
SOURCE_URL = "https://github.com/nicodes/aukio/blob/main/"

# (slug, title, files, lead). Each group becomes one section of the reference.
GROUPS = [
    ("types", "Types and constants", ["src/types/types.goose"],
     "The values every task shares. All of them live in the <code>aukio</code> namespace."),
    ("runtime", "Runtime", ["src/core/tasks.goose", "src/time/clock.goose", "src/time/interval.goose"],
     "Spawn tasks, run them, cancel them, read results and read the clock. Ordinary functions and types in the <code>aukio</code> namespace."),
    ("sync", "Channels and synchronization", ["src/sync/sync.goose"],
     "Single-thread primitives between tasks: a bounded channel, a oneshot and a notify. Wait on them with the coroutines below."),
    ("streams", "Streams", ["src/io/net.goose"],
     "Addresses, TCP listeners and streams. They are real sockets on Linux and macOS and in-memory streams on the simulation backend; on Windows the calls that would open a socket report <code>Err.Unsupported</code>. Wait for them with the coroutines below."),
    ("os", "Descriptors, console, signals and resizes", ["src/io/source.goose", "src/io/os.goose", "src/coro/source.goose"],
     "What a terminal program waits on: a watched file descriptor (Linux and macOS), the console (Windows), signals (Linux and macOS) and "
     "window resizes. Wait with the coroutines below. They use the operating system's own waiting when the "
     "real backend is on, which is the default."),
    ("processes", "Child processes", ["src/proc/command.goose", "src/proc/pipe.goose", "src/proc/process.goose"],
     "Build a command, start it as a child process with piped standard streams and extra pipes, find programs on the PATH, and stop, "
     "wait for and release children. The same calls work on Linux, macOS and Windows and, with scripted children, on the simulation "
     "backend. Read, write and wait with the coroutines below."),
    ("files", "Files and folders", ["src/io/fs.goose"],
     "The kind of a path without following a link, a private folder, the removal of a tree that never follows a link, and a file lock "
     "the system releases when its holder dies. Plain blocking calls on Linux, macOS and Windows."),
    ("coroutines", "Coroutines", ["src/coro/leaves.goose", "src/coro/compound.goose", "src/coro/channel.goose", "src/coro/net.goose", "src/coro/comb.goose",
                                  "src/coro/process.goose"],
     "Operations a task waits on, in the <code>aukio</code> namespace. Call one from a coroutine like any function."),
    ("deprecated", "Deprecated coroutine names", ["src/coro/deprecated.goose"],
     "The coroutine names from before Goose supported namespaced coroutines. Each one forwards to its <code>aukio::*</code> coroutine and a call "
     "warns with the new name. They are removed in the next minor release."),
    ("testing", "The simulation backend", ["src/sim/testing.goose", "src/sim/scripts.goose"],
     "Choose the simulation backend at run time, inspect what the runtime holds, create in-memory streams, script child processes and inject faults. These live in the "
     "<code>aukio_testing</code> namespace because Goose has no nested namespaces."),
    ("backends", "Operating-system backends", ["sys/linux.goose", "sys/macos.goose", "sys/windows.goose"],
     "Exactly one of these is imported, through the generated <code>platform/aukio.goose</code>. They share the <code>aukio_sys</code> "
     "namespace and the same functions."),
]

ITEM = re.compile(r"^(?:deprecated \"[^\"]*\" )?(coro fn|fn|root struct|struct|enum|let|var) ([A-Za-z_][A-Za-z0-9_]*(?:::[A-Za-z_][A-Za-z0-9_]*)?)")
SKIP_PRIVATE = re.compile(r"^detail_")
# The functions every operating-system backend provides. Their other declarations (system structs, flags, buffers and
# helpers) are internal and not part of the reference.
BACKEND_API = {"os", "process_id", "clock_ns", "init", "original_signal_mask", "source_add", "source_arm", "source_remove",
               "console_handle", "signal_begin", "signal_end", "resize_signal", "resize_begin", "resize_end", "wait",
               "sock_open", "sock_listen", "sock_connect", "sock_register", "sock_unregister", "sock_accept", "sock_recv", "sock_send",
               "sock_shutdown_write", "sock_close", "sock_so_error", "sock_nodelay", "sock_name", "err_of", "accept_retry",
               "WINDOWS_PATHS", "is_program", "pipe_open", "pipe_register", "pipe_unregister", "pipe_read", "pipe_write", "pipe_close",
               "child_end_close", "child_number", "spawn", "proc_arm", "proc_disarm", "proc_poll", "proc_signal", "proc_release",
               "reap_orphans", "fs_kind", "fs_private_dir", "fs_lock", "fs_close", "fs_root", "fs_enter", "fs_device", "fs_unlink",
               "fs_rmdir", "fs_list", "fs_name_text"}
EXAMPLES = ("hello", "echo", "client", "gameloop", "timeouts", "channels", "simulation", "supervisor")


def code_spans(text):
    return re.sub(r"`([^`]+)`", lambda m: f"<code>{escape(m.group(1))}</code>", escape(text, quote=False))


def namespace_of(text):
    match = re.search(r"^namespace ([A-Za-z_][A-Za-z0-9_]*);", text, re.MULTILINE)
    return match.group(1) if match else None


def top_level_items(text):
    """Yield (comment lines, line number, kind, name, block lines) for every top-level declaration."""
    lines = text.split("\n")
    comments = []
    index = 0
    while index < len(lines):
        line = lines[index]
        if line.startswith("//"):
            comments.append(line[2:].strip())
            index += 1
            continue
        match = ITEM.match(line)
        if not match:
            comments = []
            index += 1
            continue
        start, end, depth, seen = index, index, 0, False
        while end < len(lines):
            depth += lines[end].count("{") - lines[end].count("}")
            seen = seen or "{" in lines[end]
            if (seen and depth == 0) or (not seen and lines[end].rstrip().endswith(";")):
                break
            end += 1
        yield comments, start + 1, match.group(1), match.group(2), lines[start:end + 1]
        comments = []
        index = end + 1


def signature(kind, block):
    text = "\n".join(block)
    if kind in ("fn", "coro fn"):
        depth, seen = 0, False
        for position, char in enumerate(text):
            if char == "(":
                depth, seen = depth + 1, True
            elif char == ")":
                depth -= 1
            elif char == "{" and seen and depth == 0:
                return re.sub(r"\s+", " ", text[:position]).strip()
        raise ValueError("no function body in " + block[0])
    if kind in ("let", "var"):
        return re.sub(r"\s+", " ", text).strip()
    return text


def build_api(checkout):
    html, rows, names, used = [], [], set(), set()
    for slug, title, files, lead in GROUPS:
        section = [f'<section><h2 id="api-{slug}">{escape(title)}</h2>', f"<p>{lead}</p>"]
        for relative in files:
            text = (checkout / relative).read_text(encoding="utf-8")
            space = namespace_of(text)
            for comments, line, kind, name, block in top_level_items(text):
                if SKIP_PRIVATE.match(name) or (space == "aukio_sys" and name not in BACKEND_API):
                    continue
                if not comments:
                    raise ValueError(f"Describe {name} with a // comment above it ({relative}:{line})")
                qualified = f"{space}::{name}" if space else name
                names.add(qualified)
                if space == "aukio_sys":
                    identifier = f"api-{Path(relative).stem}-{name}"
                    label = f"{qualified} ({Path(relative).stem})"
                else:
                    identifier = "api-" + qualified.replace("::", "-").lower()
                    if identifier in used:
                        identifier += "-" + kind.replace(" ", "-")
                    label = qualified
                used.add(identifier)
                rows.append((slug, identifier, label, kind))
                section.append(
                    f'<div class="api-entry" id="{identifier}">'
                    f'<div class="api-head"><span class="api-kind">{escape(kind)}</span> <a href="#{identifier}">{escape(label)}</a>'
                    f'<a class="api-source" href="{SOURCE_URL}{relative}#L{line}">{relative}:{line}</a></div>'
                    f'<pre tabindex="0"><code>{escape(signature(kind, block))}</code></pre>'
                    f"<p>{code_spans(' '.join(comments))}</p></div>"
                )
        section.append("</section>")
        html.append("\n".join(section))
    return "\n".join(html), rows, names


def listing(name, body):
    return (
        f'<div class="listing"><div class="listing-bar"><strong><span class="file-icon" aria-hidden="true"></span>{escape(name)}</strong>'
        f'<button type="button" class="copy" data-copy aria-label="Copy {escape(name)}" hidden></button></div>'
        f'<pre tabindex="0"><code>{escape(body.rstrip())}</code></pre></div>'
    )


def figure(command, output):
    return (
        f'<figure class="output"><figcaption class="command-bar"><span class="terminal-prompt" aria-hidden="true">$</span>'
        f'<code>{escape(command)}</code><button type="button" class="copy" data-copy aria-label="Copy command" hidden></button></figcaption>'
        f"<pre>{escape(output.rstrip())}</pre></figure>"
    )


def check_names(template, names):
    """Fail when a page names an Aukio symbol that the source no longer has."""
    prose = re.sub(r"<pre.*?</pre>|\{\{[^}]*\}\}", "", template, flags=re.DOTALL)
    coroutines = {n for n in names if n.startswith("aukio_") and "::" not in n}
    known = {n.split("::")[-1] for n in names} | coroutines
    for match in re.finditer(r"\baukio(?:_sys|_testing)?::([A-Za-z_][A-Za-z0-9_]*)", prose):
        if match.group(1) not in known:
            raise ValueError(f"A page names {match.group(0)}, which is not in the source")
    for match in re.finditer(r"\baukio_([a-z][a-z0-9_]*)\b", prose):
        whole = match.group(0)
        if whole not in coroutines and not re.match(r"aukio_(sys|libc|anchor|testing)", whole) and whole not in {"aukio_sys", "aukio_testing"}:
            raise ValueError(f"A page names {whole}, which is not in the source")


def newest_results(checkout):
    files = sorted((checkout / "benchmarks" / "results").glob("*.json"))
    if not files:
        raise ValueError("benchmarks/results has no results file")
    return files[-1], json.loads(files[-1].read_text(encoding="utf-8"))


def median(values):
    return statistics.median(values)


def bench_meta(checkout):
    path, data = newest_results(checkout)
    release = path.stem.split("-v", 1)[1]
    rows = [("Date", data["date"]), ("Measured release", f"Aukio v{release} (commit {data['commit'][:10]})"),
            ("Machine", data["machine"]), ("Operating system", f"{data['os']} (kernel {data['kernel']})"),
            ("Pinning", f"<code>{escape(data['pinning'])}</code>"),
            ("Compilers", escape("; ".join(v for v in data["compilers"].values() if v))),
            ("Build flags", escape("; ".join(data["build_flags"].values()))),
            ("Reference", escape("; ".join(f"{k} {v}" for k, v in data["reference"].items())))]
    body = "".join(f"<tr><th scope=\"row\">{escape(k)}</th><td>{v if k == 'Pinning' else escape(v) if k not in ('Compilers', 'Reference', 'Build flags') else v}</td></tr>" for k, v in rows)
    return f'<div class="table-scroll"><table><tbody>{body}</tbody></table></div><p>Source file: <code>benchmarks/results/{escape(path.name)}</code>.</p>'


def bench_table(checkout):
    _path, data = newest_results(checkout)
    micro = data["benchmarks"]["micro"]["baseline"]["rows"]
    names = ["aukio", "tokio"]
    merged = {}
    for row in micro:
        label = re.sub(r", (aukio|tokio) \(bytes each\)", " (bytes each)", row["name"])
        merged.setdefault(label, {}).update(row["runs"])
    lines = []
    for label, runs in merged.items():
        cells = []
        for name in names:
            v = runs.get(name)
            cells.append("<td>" + (f"{median(v):.0f} ({min(v):.0f}-{max(v):.0f})" if v else "n/a") + "</td>")
        a, t = runs.get("aukio"), runs.get("tokio")
        ratio = f"{median(t) / median(a):.1f}x" if a and t and median(a) else ""
        lines.append(f"<tr><td>{escape(label)}</td>{''.join(cells)}<td>{ratio}</td></tr>")
    return ('<div class="table-scroll"><table><thead><tr><th>Benchmark</th><th>Aukio</th><th>Tokio</th><th>Tokio / Aukio</th></tr></thead>'
            f'<tbody>{"".join(lines)}</tbody></table></div>')


def bench_echo(checkout):
    _path, data = newest_results(checkout)
    servers = data["benchmarks"]["echo"]["baseline"]["servers"]
    rates = list(servers["aukio"]["rates"])
    lines = []
    for rate in rates:
        cells = []
        for name in ("aukio", "tokio"):
            runs = servers[name]["rates"][rate]
            p50, p99 = median([r["p50"] for r in runs]), median([r["p99"] for r in runs])
            cells.append(f"<td>{p50:.0f}</td><td>{p99:.0f}</td>")
        lines.append(f"<tr><td>{int(rate):,}/s</td>{''.join(cells)}</tr>")
    extra = []
    for name in ("aukio", "tokio"):
        ping = median([p["p50"] for p in servers[name]["ping"]])
        extra.append((name, f"{ping:.0f}", f"{servers[name]['cpu_us_per_request']:.2f}"))
    tail = "".join(f"<tr><td>{n.capitalize()}: one connection round trip p50 (us), server CPU per request (us)</td><td colspan=\"4\">{a} us, {b} us</td></tr>" for n, a, b in extra)
    return ('<div class="table-scroll"><table><thead><tr><th>Request rate</th><th>Aukio p50 (us)</th><th>Aukio p99 (us)</th>'
            '<th>Tokio p50 (us)</th><th>Tokio p99 (us)</th></tr></thead>'
            f'<tbody>{"".join(lines)}{tail}</tbody></table></div>')


def bench_fs(checkout):
    _path, data = newest_results(checkout)
    rows = data["benchmarks"]["fs"]["baseline"]["rows"]
    lines = []
    for row in rows:
        ms = row["ms"]
        calls = ""
        if "calls" in row:
            calls = f"{median(row['calls']):.0f} calls, longest {median(row['longest_call_ms']):.1f} ms"
        lines.append(f"<tr><td>{escape(row['name'])}</td><td>{row['entries']:,}</td>"
                     f"<td>{median(ms):.0f} ({min(ms):.0f}-{max(ms):.0f})</td><td>{median(row['peak_kib']) / 1024:.1f}</td>"
                     f"<td>{calls}</td></tr>")
    return ('<div class="table-scroll"><table><thead><tr><th>Tree</th><th>Entries removed</th><th>Time (ms)</th>'
            '<th>Peak memory (MiB)</th><th>Calls</th></tr></thead>'
            f'<tbody>{"".join(lines)}</tbody></table></div>')


def copy_downloads(checkout):
    target = HERE / "downloads"
    shutil.rmtree(target, ignore_errors=True)
    target.mkdir()
    for example in EXAMPLES:
        for name in ("main", "tasks"):
            shutil.copyfile(checkout / "examples" / example / f"{name}.goose", target / f"{example}-{name}.goose")
    shutil.copyfile(checkout / "examples" / "supervisor" / "engine.goose", target / "supervisor-engine.goose")
    shutil.copyfile(checkout / "tools" / "gen_platform.goose", target / "gen_platform.goose")


def expand(template, checkout, api):
    api_html, rows, names = api
    check_names(template, names)
    template = re.sub(r"\{\{file:([A-Za-z_.-]+)\}\}",
                      lambda m: listing(m.group(1), (HERE / "downloads" / m.group(1)).read_text(encoding="utf-8")), template)
    template = re.sub(r"\{\{output:([a-z]+):([^}]+)\}\}",
                      lambda m: figure(m.group(2), (checkout / "tests" / "expected" / f"{m.group(1)}.out").read_text(encoding="utf-8")),
                      template)
    index = []
    for slug, title, *_ in GROUPS:
        links = ", ".join(f'<a href="#{i}"><code>{escape(label)}</code></a>' for group, i, label, _kind in rows if group == slug)
        index.append(f'<div><dt><a href="#api-{slug}">{escape(title)}</a></dt><dd>{links}</dd></div>')
    template = template.replace("{{api-index}}", '<dl class="api-map">' + "".join(index) + "</dl>")
    css = (HERE / "src" / "local.css").read_text(encoding="utf-8").strip()
    template = template.replace("{{style}}", f"<style>\n{css}\n</style>")
    if "{{bench-meta}}" in template:
        template = (template.replace("{{bench-meta}}", bench_meta(checkout)).replace("{{bench-table}}", bench_table(checkout))
                    .replace("{{bench-echo}}", bench_echo(checkout)).replace("{{bench-fs}}", bench_fs(checkout)))
    return template.replace("{{api}}", api_html)


def main():
    checkout = Path(sys.argv[1]).resolve(strict=True)
    copy_downloads(checkout)
    api = build_api(checkout)
    for source in sorted((HERE / "src").glob("*.in.html")):
        target = HERE / "pages" / source.name.replace(".in.html", ".html")
        target.write_text(expand(source.read_text(encoding="utf-8"), checkout, api), encoding="utf-8")
        print(f"Wrote {target.name}")


if __name__ == "__main__":
    main()
